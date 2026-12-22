/// Слои отрисовки ГИС-графа тепловых сетей поверх `FlutterMap`:
/// - полилинии с трёхканальным кодированием и halo-подсветкой выделения;
/// - маркеры узлов (ТК-квадрат, Стык-ромб, Тройник-круг) с масштабированием граничных узлов;
/// - подписи вдоль труб `Ду150 • ППУ-ПЭ • 2019` на крупном зуме (`zoom >= 16`);
/// - пульсирующий слой аварийных участков (резерв красного цвета).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../models/heating_network_models.dart';
import '../../models/incident_models.dart';
import '../../utils/heating_network_geometry.dart';
import '../../utils/heating_network_styles.dart';

/// Совмещает концы параллельных линий на повороте из двух участков.
/// На тройниках оставляем независимые отводы под обозначением узла.
Map<(String, bool), LatLng> _pipeJoints(
    List<PipeSegmentModel> segments, Map<String, bool> flow, double zoom) {
  final adjacent = <String, List<({bool entering, LatLng node, LatLng near})>>{};
  for (final s in segments) {
    final reversed = flow[s.localUuid];
    if (reversed == null || s.pipeCount < 2 || s.coordinates.length < 2 || s.isDeleted) continue;
    final points = s.coordinates;
    (adjacent[s.startNodeLocalUuid] ??= []).add((
      entering: reversed, node: points.first, near: points[1]));
    (adjacent[s.endNodeLocalUuid] ??= []).add((
      entering: !reversed, node: points.last, near: points[points.length - 2]));
  }
  final result = <(String, bool), LatLng>{};
  for (final e in adjacent.entries) {
    final list = e.value;
    if (e.key.isEmpty || list.length != 2 || list.first.entering == list.last.entering) continue;
    final incoming = list.first.entering ? list.first : list.last;
    final outgoing = list.first.entering ? list.last : list.first;
    final node = incoming.node;
    if (haversineDistanceM(node, outgoing.node) > .5) continue;
    final gap = supplyReturnOffsetMetersForZoom(zoom, latitudeDeg: node.latitude);
    for (final supply in [true, false]) {
      final points = offsetPolylineMeters([incoming.near, node, outgoing.near], supply ? gap : -gap);
      if (points.length != 3) continue;
      result[(e.key, supply)] = points[1];
    }
  }
  return result;
}

/// Собирает полилинии теплосети (включая параллельную пару «Подача / Обратка»,
/// подсветку сети при наведении на 3D-котельную и halo-свечение выделения/hover).
List<Polyline> buildHeatingNetworkPolylines({
  required List<PipeSegmentModel> segments,
  List<NetworkNodeModel> nodes = const [],
  Map<String, bool>? flowDirections,
  required NetworkColorMode colorMode,
  required Brightness brightness,
  double currentZoom = 15.0,
  int? filterBoilerHouseId,
  PipeContour? contourFilter,
  String? selectedSegmentLocalUuid,
  String? hoveredSegmentLocalUuid,
  int? hoveredBoilerHouseId,
  Set<String> hoveredBoilerSegmentUuids = const {},
  Set<int> emergencySegmentIds = const {},
  Map<int, String> emergencySegmentColorStatuses = const {},
}) {
  final hasSelection = selectedSegmentLocalUuid != null;
  final hasHover = hoveredSegmentLocalUuid != null;
  final hasBoilerHover = hoveredBoilerHouseId != null;
  final dual = colorMode == NetworkColorMode.supplyReturn;
  final flow = flowDirections ?? (dual
      ? segmentReversedByFlow(nodes: nodes, segments: segments) : const <String, bool>{});
  final joints = _pipeJoints(segments, flow, currentZoom);
  final channels = <Polyline>[];
  final normalPolylines = <Polyline>[];
  final boilerHoverHaloPolylines = <Polyline>[];
  final boilerHoverMainPolylines = <Polyline>[];
  final hoverHaloPolylines = <Polyline>[];
  final hoverMainPolylines = <Polyline>[];
  final selectedHaloPolylines = <Polyline>[];
  final selectedMainPolylines = <Polyline>[];

  for (final seg in segments) {
    if (seg.isDeleted || seg.coordinates.length < 2) continue;
    if (!seg.contour.matchesFilter(contourFilter)) continue;
    if (filterBoilerHouseId != null &&
        seg.boilerHouseId != null &&
        seg.boilerHouseId != filterBoilerHouseId) {
      continue;
    }

    final isSelected = seg.localUuid == selectedSegmentLocalUuid;
    final isHovered = seg.localUuid == hoveredSegmentLocalUuid;
    final isEmergency = seg.backendId != null && emergencySegmentIds.contains(seg.backendId);
    final emergencySeverity =
        (seg.backendId != null ? emergencySegmentColorStatuses[seg.backendId!] : null) ?? 'full';
    final belongsToHoveredBoiler = hasBoilerHover &&
        (seg.boilerHouseId == null || seg.boilerHouseId == hoveredBoilerHouseId) &&
        (seg.boilerHouseId == hoveredBoilerHouseId ||
            hoveredBoilerSegmentUuids.contains(seg.localUuid));
    final isBoilerDimmed =
        hasBoilerHover && !belongsToHoveredBoiler && !isSelected && !isHovered;

    final style = resolvePipeStyle(
      seg,
      mode: colorMode,
      isSelected: isSelected,
      hasAnySelection: hasSelection,
      isHovered: isHovered,
      hasAnyHover: hasHover,
      isEmergency: isEmergency,
      emergencySeverity: emergencySeverity,
      brightness: brightness,
    );

    final effectiveOpacity = isBoilerDimmed
        ? (isEmergency ? 0.22 : 0.18)
        : style.opacity;
    final effectiveStrokeBoost =
        (belongsToHoveredBoiler && !isSelected && !isHovered) ? 1.4 : 0.0;

    if (colorMode == NetworkColorMode.supplyReturn) {
      final dualPipe = seg.pipeCount >= 2;
      final singleWidth = (style.strokeWidth + effectiveStrokeBoost);
      final dualWidth = dualPipe
          ? ((style.strokeWidth + effectiveStrokeBoost) * 0.76).clamp(2.2, 5.4)
          : singleWidth;

      if (style.selectionHaloColor != null) {
        final haloPoly = Polyline(
          points: seg.coordinates,
          color: isSelected
              ? style.selectionHaloColor!.withValues(alpha: 0.85)
              : style.selectionHaloColor!,
          strokeWidth: dualPipe ? (style.selectionHaloWidth + 4.5) : style.selectionHaloWidth,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
        );
        if (isSelected) {
          selectedHaloPolylines.add(haloPoly);
        } else {
          hoverHaloPolylines.add(haloPoly);
        }
      } else if (belongsToHoveredBoiler) {
        boilerHoverHaloPolylines.add(
          Polyline(
            points: seg.coordinates,
            color: HeatingNetworkPalette.boiler3dConnectedHouse
                .withValues(alpha: brightness == Brightness.dark ? 0.52 : 0.38),
            strokeWidth: (dualPipe ? dualWidth * 2.0 + 7.5 : singleWidth + 7.5),
            strokeCap: StrokeCap.round,
            strokeJoin: StrokeJoin.round,
          ),
        );
      }

      final Color baseSupply = isEmergency
          ? (emergencySeverity == 'partial'
              ? HeatingNetworkPalette.emergencyPartial
              : HeatingNetworkPalette.emergencyFull)
          : (seg.isDraft
              ? HeatingNetworkPalette.draft
              : HeatingNetworkPalette.supplyPipe);
      final Color baseReturn = isEmergency
          ? (emergencySeverity == 'partial'
              ? HeatingNetworkPalette.emergencyPartial
              : HeatingNetworkPalette.emergencyFull)
          : (seg.isDraft
              ? HeatingNetworkPalette.draft
              : HeatingNetworkPalette.returnPipe);

      final supplyColor =
          (isHovered && !isSelected && !isEmergency)
              ? brightenPipeColorForHover(baseSupply).withValues(alpha: effectiveOpacity)
              : baseSupply.withValues(alpha: effectiveOpacity);
      final returnColor =
          (isHovered && !isSelected && !isEmergency)
              ? brightenPipeColorForHover(baseReturn).withValues(alpha: effectiveOpacity)
              : baseReturn.withValues(alpha: effectiveOpacity);

      final targetBucket = isSelected
          ? selectedMainPolylines
          : (isHovered
              ? hoverMainPolylines
              : (belongsToHoveredBoiler ? boilerHoverMainPolylines : normalPolylines));

      if (dualPipe) {
        final halfOffsetM = supplyReturnOffsetMetersForZoom(
          currentZoom,
          latitudeDeg: seg.coordinates.first.latitude,
        );
        if (seg.layingMethod == LayingMethod.channel || seg.layingMethod == LayingMethod.tunnel) {
          final gapPx = metersToScreenPixels(meters: halfOffsetM,
              latitudeDeg: seg.coordinates.first.latitude, zoom: currentZoom);
          channels.add(Polyline(
            points: seg.coordinates,
            color: HeatingNetworkPalette.channelBorder.withValues(alpha: .84 * effectiveOpacity),
            strokeWidth: 2 * gapPx + dualWidth + 4,
            strokeCap: StrokeCap.round,
            strokeJoin: StrokeJoin.round,
          ));
        }
        final signedOffset = flow[seg.localUuid] == true ? -halfOffsetM : halfOffsetM;
        List<LatLng> shifted(bool supply) {
          final pts = offsetPolylineMeters(seg.coordinates, supply ? signedOffset : -signedOffset);
          pts.first = joints[(seg.startNodeLocalUuid, supply)] ?? pts.first;
          pts.last = joints[(seg.endNodeLocalUuid, supply)] ?? pts.last;
          return pts;
        }
        final supplyPts = shifted(true);
        final returnPts = shifted(false);
        targetBucket.add(
          Polyline(
            points: returnPts,
            color: returnColor,
            strokeWidth: dualWidth,
            pattern: style.pattern,
            strokeCap: StrokeCap.round,
            strokeJoin: StrokeJoin.round,
          ),
        );
        targetBucket.add(
          Polyline(
            points: supplyPts,
            color: supplyColor,
            strokeWidth: dualWidth,
            pattern: style.pattern,
            strokeCap: StrokeCap.round,
            strokeJoin: StrokeJoin.round,
          ),
        );
      } else {
        targetBucket.add(
          Polyline(
            points: seg.coordinates,
            color: supplyColor,
            strokeWidth: singleWidth,
            pattern: style.pattern,
            borderStrokeWidth: style.borderStrokeWidth,
            borderColor: style.borderColor,
            strokeCap: StrokeCap.round,
            strokeJoin: StrokeJoin.round,
          ),
        );
      }
      continue;
    }

    if (style.selectionHaloColor != null) {
      final haloPoly = Polyline(
        points: seg.coordinates,
        color: isSelected
            ? style.selectionHaloColor!.withValues(alpha: 0.85)
            : style.selectionHaloColor!,
        strokeWidth: style.selectionHaloWidth,
        strokeCap: StrokeCap.round,
        strokeJoin: StrokeJoin.round,
      );
      if (isSelected) {
        selectedHaloPolylines.add(haloPoly);
      } else {
        hoverHaloPolylines.add(haloPoly);
      }
    } else if (belongsToHoveredBoiler) {
      boilerHoverHaloPolylines.add(
        Polyline(
          points: seg.coordinates,
          color: HeatingNetworkPalette.boiler3dConnectedHouse
              .withValues(alpha: brightness == Brightness.dark ? 0.52 : 0.38),
          strokeWidth: style.strokeWidth + 8.0,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
        ),
      );
    }

    final poly = Polyline(
      points: seg.coordinates,
      color: isBoilerDimmed
          ? style.color.withValues(alpha: effectiveOpacity)
          : style.color,
      strokeWidth: style.strokeWidth + effectiveStrokeBoost,
      pattern: style.pattern,
      borderStrokeWidth: style.borderStrokeWidth,
      borderColor: isBoilerDimmed && style.borderStrokeWidth > 0
          ? style.borderColor.withValues(alpha: effectiveOpacity)
          : style.borderColor,
      strokeCap: StrokeCap.round,
      strokeJoin: StrokeJoin.round,
    );

    if (isSelected) {
      selectedMainPolylines.add(poly);
    } else if (isHovered) {
      hoverMainPolylines.add(poly);
    } else if (belongsToHoveredBoiler) {
      boilerHoverMainPolylines.add(poly);
    } else {
      normalPolylines.add(poly);
    }
  }

  return [
    ...channels,
    ...normalPolylines,
    ...boilerHoverHaloPolylines,
    ...boilerHoverMainPolylines,
    ...hoverHaloPolylines,
    ...hoverMainPolylines,
    ...selectedHaloPolylines,
    ...selectedMainPolylines,
  ];
}

/// Строит компактные ГИС-маркеры узлов теплосети:
/// - `heat_chamber` / `pavilion`: квадрат с подписью `ТК-14` (`zoom >= 13`, подпись `>= 15`);
/// - `junction` (Стык): белый ромб с тёмной обводкой (`zoom >= 14`), визуально «разрубает» линию;
/// - `tee` (Тройник): компактный круг с контрастным центром (`zoom >= 14`).
/// Начальный и конечный узлы выделенного сегмента показываются всегда и увеличены (`1.35x`).
List<Marker> buildHeatingNetworkNodeMarkers({
  required List<NetworkNodeModel> nodes,
  required double currentZoom,
  required Brightness brightness,
  int? filterBoilerHouseId,
  String? selectedNodeLocalUuid,
  Set<String> highlightedEndpointUuids = const {},
  int? hoveredBoilerHouseId,
  Set<String> hoveredBoilerNodeUuids = const {},
  Set<int> emergencyNodeIds = const {},
  void Function(NetworkNodeModel node)? onNodeTap,
}) {
  final markers = <Marker>[];
  final isDark = brightness == Brightness.dark;
  final hasBoilerHover = hoveredBoilerHouseId != null;

  for (final node in nodes) {
    if (node.isDeleted) continue;
    if (filterBoilerHouseId != null &&
        node.boilerHouseId != null &&
        node.boilerHouseId != filterBoilerHouseId) {
      continue;
    }

    final isSelected = node.localUuid == selectedNodeLocalUuid;
    final isEndpointHighlight = highlightedEndpointUuids.contains(node.localUuid);
    final isEmergency = node.backendId != null && emergencyNodeIds.contains(node.backendId);
    final belongsToHoveredBoiler = hasBoilerHover &&
        (node.boilerHouseId == null || node.boilerHouseId == hoveredBoilerHouseId) &&
        (node.boilerHouseId == hoveredBoilerHouseId ||
            hoveredBoilerNodeUuids.contains(node.localUuid));
    final isBoilerDimmed =
        hasBoilerHover && !belongsToHoveredBoiler && !isSelected && !isEndpointHighlight;
    final forceShow = isSelected || isEndpointHighlight || (isEmergency && !isBoilerDimmed);

    // Узлы котельной и ввода в дом перекрываются основными пинами карты —
    // показываем их только при выделении граничного сегмента или самого узла.
    if ((node.nodeType == NetworkNodeType.boilerHouse ||
            node.nodeType == NetworkNodeType.buildingEntry) &&
        !forceShow) {
      continue;
    }

    if (!forceShow) {
      if ((node.nodeType == NetworkNodeType.ctp || node.nodeType == NetworkNodeType.pns) &&
          currentZoom < (belongsToHoveredBoiler ? 11.5 : 12.5)) {
        continue;
      }
      if ((node.nodeType == NetworkNodeType.heatChamber ||
              node.nodeType == NetworkNodeType.pavilion) &&
          currentZoom < (belongsToHoveredBoiler ? 12.0 : 13.0)) {
        continue;
      }
      if ((node.nodeType == NetworkNodeType.junction ||
              node.nodeType == NetworkNodeType.tee ||
              node.nodeType == NetworkNodeType.fixedSupport ||
              node.nodeType == NetworkNodeType.compensator) &&
          currentZoom < (belongsToHoveredBoiler ? 12.5 : 13.3)) {
        continue;
      }
    }

    final showChamberLabel = !isBoilerDimmed &&
        (((node.nodeType == NetworkNodeType.heatChamber ||
                    node.nodeType == NetworkNodeType.pavilion) &&
                (currentZoom >= 15.0 ||
                    isSelected ||
                    isEndpointHighlight ||
                    (belongsToHoveredBoiler && currentZoom >= 13.5)) &&
                (node.name ?? '').trim().isNotEmpty) ||
            ((node.nodeType == NetworkNodeType.ctp || node.nodeType == NetworkNodeType.pns) &&
                (currentZoom >= 14.5 ||
                    isSelected ||
                    isEndpointHighlight ||
                    (belongsToHoveredBoiler && currentZoom >= 13.0)) &&
                (node.name ?? '').trim().isNotEmpty));

    final double scale = (isSelected || isEndpointHighlight)
        ? 1.35
        : (belongsToHoveredBoiler ? 1.15 : 1.0);

    final Widget rawIconWidget = _buildNodeGlyph(
      node: node,
      scale: scale,
      isDark: isDark,
      isSelected: isSelected,
      isEndpointHighlight: isEndpointHighlight || belongsToHoveredBoiler,
      isEmergency: isEmergency && !isBoilerDimmed,
      showLabel: showChamberLabel,
    );
    final Widget iconWidget = isBoilerDimmed
        ? Opacity(opacity: 0.16, child: rawIconWidget)
        : rawIconWidget;

    markers.add(
      Marker(
        key: ValueKey('hn_node_${node.localUuid}'),
        point: node.latLng,
        width: showChamberLabel ? 88 : 32 * scale,
        height: showChamberLabel ? 44 : 32 * scale,
        alignment: Alignment.center,
        child: Tooltip(
          message: '${node.displayName} (${node.nodeType.title})',
          waitDuration: const Duration(milliseconds: 350),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onNodeTap != null ? () => onNodeTap(node) : null,
            child: Center(child: iconWidget),
          ),
        ),
      ),
    );
  }

  return markers;
}

Widget _buildNodeGlyph({
  required NetworkNodeModel node,
  required double scale,
  required bool isDark,
  required bool isSelected,
  required bool isEndpointHighlight,
  required bool isEmergency,
  required bool showLabel,
}) {
  final Color borderColor = isEmergency
      ? HeatingNetworkPalette.emergencyFull
      : (isSelected || isEndpointHighlight)
          ? (isDark ? Colors.white : const Color(0xFF0F172A))
          : const Color(0xFF0F172A);

  final Color glowColor = isEmergency
      ? HeatingNetworkPalette.emergencyFull.withValues(alpha: 0.45)
      : (isSelected || isEndpointHighlight)
          ? (isDark
              ? Colors.white.withValues(alpha: 0.45)
              : HeatingNetworkPalette.selectionGlowLight.withValues(alpha: 0.7))
          : Colors.black.withValues(alpha: 0.25);

  Widget shape;
  switch (node.nodeType) {
    case NetworkNodeType.ctp:
      // ЦТП — бирюзовый скруглённый квадрат с буквой «Ц» (строго без красного)
      final size = 19.0 * scale;
      shape = Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: HeatingNetworkPalette.steelPpm,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: Colors.white, width: isSelected ? 2.4 : 1.8),
          boxShadow: [BoxShadow(color: glowColor, blurRadius: isSelected ? 8 : 3)],
        ),
        child: Text(
          'Ц',
          style: TextStyle(
            fontSize: 10.5 * scale,
            fontWeight: FontWeight.w800,
            color: Colors.white,
            height: 1.0,
          ),
        ),
      );
      break;

    case NetworkNodeType.pns:
      // ПНС — индиго-круг с насосом (строго без красного)
      final size = 19.0 * scale;
      shape = Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: HeatingNetworkPalette.stainlessOrPp,
          border: Border.all(color: Colors.white, width: isSelected ? 2.4 : 1.8),
          boxShadow: [BoxShadow(color: glowColor, blurRadius: isSelected ? 8 : 3)],
        ),
        child: Icon(Icons.settings_rounded, size: 11.5 * scale, color: Colors.white),
      );
      break;

    case NetworkNodeType.fixedSupport:
      // Неподвижная опора (НО) — тёмно-графитовый квадрат с диагональным крестом / «НО»
      final size = 14.0 * scale;
      shape = Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: HeatingNetworkPalette.steelBare,
          borderRadius: BorderRadius.circular(2),
          border: Border.all(color: Colors.white, width: isSelected ? 2.2 : 1.5),
          boxShadow: [BoxShadow(color: glowColor, blurRadius: isSelected ? 8 : 2)],
        ),
        child: Icon(Icons.anchor_rounded, size: 9.0 * scale, color: Colors.white),
      );
      break;

    case NetworkNodeType.compensator:
      // Компенсатор — циановый значок «П» (строго без красного)
      final size = 16.0 * scale;
      shape = Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: HeatingNetworkPalette.steelPpuOc,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: Colors.white, width: isSelected ? 2.2 : 1.6),
          boxShadow: [BoxShadow(color: glowColor, blurRadius: isSelected ? 8 : 2)],
        ),
        child: Text(
          'П',
          style: TextStyle(
            fontSize: 9.5 * scale,
            fontWeight: FontWeight.w800,
            color: Colors.white,
            height: 1.0,
          ),
        ),
      );
      break;

    case NetworkNodeType.heatChamber:
    case NetworkNodeType.pavilion:
      final size = 16.0 * scale;
      shape = Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: node.hasClosedValves ? const Color(0xFFFEF3C7) : Colors.white,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: borderColor, width: isSelected ? 2.4 : 1.8),
          boxShadow: [BoxShadow(color: glowColor, blurRadius: isSelected ? 8 : 3)],
        ),
        child: node.hasClosedValves
            ? Icon(Icons.lock_rounded, size: 10 * scale, color: const Color(0xFFB45309))
            : Center(
                child: Container(
                  width: 5 * scale,
                  height: 5 * scale,
                  decoration: BoxDecoration(
                    color: borderColor,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
      );
      break;

    case NetworkNodeType.junction:
      // Белый ромб с контрастной точкой внутри — чётко показывает место смены трубы на карте
      final size = 12.5 * scale;
      shape = Transform.rotate(
        angle: math.pi / 4,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: borderColor, width: isSelected ? 2.4 : 1.9),
            boxShadow: [BoxShadow(color: glowColor, blurRadius: isSelected ? 8 : 3)],
          ),
          child: Container(
            width: 3.5 * scale,
            height: 3.5 * scale,
            decoration: BoxDecoration(
              color: HeatingNetworkPalette.pexFlex,
              borderRadius: BorderRadius.circular(0.8),
            ),
          ),
        ),
      );
      break;

    case NetworkNodeType.tee:
      final size = 12.5 * scale;
      shape = Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white,
          border: Border.all(color: borderColor, width: isSelected ? 2.4 : 2.0),
          boxShadow: [BoxShadow(color: glowColor, blurRadius: isSelected ? 8 : 3)],
        ),
        child: Container(
          width: 4.2 * scale,
          height: 4.2 * scale,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: borderColor,
          ),
        ),
      );
      break;

    case NetworkNodeType.boilerHouse:
    case NetworkNodeType.buildingEntry:
      final size = 13.0 * scale;
      shape = Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: HeatingNetworkPalette.selectionGlowLight,
          border: Border.all(color: borderColor, width: 2.2),
          boxShadow: [BoxShadow(color: glowColor, blurRadius: 8)],
        ),
      );
      break;
  }

  if (!showLabel) return shape;

  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      shape,
      const SizedBox(height: 2),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: (isDark ? const Color(0xFF0F172A) : Colors.white).withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: borderColor.withValues(alpha: 0.55),
            width: 0.8,
          ),
        ),
        child: Text(
          node.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            color: isDark ? Colors.white : const Color(0xFF0F172A),
            height: 1.1,
          ),
        ),
      ),
    ],
  );
}

/// Слой подписей вдоль участков теплотрасс (`zoom >= 14.8`, а для выделенного или
/// наведённого мышкой участка — на любом зуме `>= 12.0`).
/// Рисует компактные повернутые этикетки с цветным маркером, характеристиками и длиной
/// (`Ду150 • ППУ-ПЭ • 152 м`) с защитой от перекрытия соседних подписей.
class PipeSegmentLabelsLayer extends StatelessWidget {
  final List<PipeSegmentModel> segments;
  final int? filterBoilerHouseId;
  final PipeContour? contourFilter;
  final String? selectedSegmentLocalUuid;
  final String? hoveredSegmentLocalUuid;
  final Set<String>? onlySegmentUuids;
  final NetworkColorMode colorMode;
  final double minZoom;
  final Map<String, bool> flowDirections;
  final bool Function(Rect)? coversLabel;

  const PipeSegmentLabelsLayer({
    super.key,
    required this.segments,
    this.filterBoilerHouseId,
    this.contourFilter,
    this.selectedSegmentLocalUuid,
    this.hoveredSegmentLocalUuid,
    this.onlySegmentUuids,
    this.colorMode = NetworkColorMode.material,
    this.minZoom = 14.8,
    this.flowDirections = const {},
    this.coversLabel,
  });

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.maybeOf(context);
    if (camera == null || segments.isEmpty) {
      return const SizedBox.shrink();
    }
    final hasFocusSeg = selectedSegmentLocalUuid != null || hoveredSegmentLocalUuid != null;
    if (camera.zoom < minZoom && (!hasFocusSeg || camera.zoom < 12.0)) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return IgnorePointer(
      child: CustomPaint(
        painter: _PipeSegmentLabelsPainter(
          camera: camera,
          segments: segments,
          filterBoilerHouseId: filterBoilerHouseId,
          contourFilter: contourFilter,
          selectedSegmentLocalUuid: selectedSegmentLocalUuid,
          hoveredSegmentLocalUuid: hoveredSegmentLocalUuid,
          onlySegmentUuids: onlySegmentUuids,
          colorMode: colorMode,
          minZoom: minZoom,
          flowDirections: flowDirections,
          coversLabel: coversLabel,
          isDark: isDark,
        ),
        size: Size(camera.size.x, camera.size.y),
      ),
    );
  }
}

class _PipeSegmentLabelsPainter extends CustomPainter {
  final MapCamera camera;
  final List<PipeSegmentModel> segments;
  final int? filterBoilerHouseId;
  final PipeContour? contourFilter;
  final String? selectedSegmentLocalUuid;
  final String? hoveredSegmentLocalUuid;
  final Set<String>? onlySegmentUuids;
  final NetworkColorMode colorMode;
  final double minZoom;
  final Map<String, bool> flowDirections;
  final bool Function(Rect)? coversLabel;
  final bool isDark;

  _PipeSegmentLabelsPainter({
    required this.camera,
    required this.segments,
    required this.filterBoilerHouseId,
    required this.contourFilter,
    required this.selectedSegmentLocalUuid,
    required this.hoveredSegmentLocalUuid,
    required this.onlySegmentUuids,
    required this.colorMode,
    required this.minZoom,
    required this.flowDirections,
    required this.coversLabel,
    required this.isDark,
  });

  void _paintFlow(Canvas canvas, Rect viewport, Offset a, Offset b,
      PipeSegmentModel segment, bool reverse) {
    final delta = reverse ? a - b : b - a;
    final length = delta.distance;
    if (length < 52) return;
    final along = delta / length;
    final left = Offset(along.dy, -along.dx);
    final lat = segment.coordinates.first.latitude;
    final gap = segment.pipeCount < 2 ? 0.0 : metersToScreenPixels(
      meters: supplyReturnOffsetMetersForZoom(camera.zoom, latitudeDeg: lat),
      latitudeDeg: lat, zoom: camera.zoom);
    final start = (reverse ? b : a) + left * gap;
    final center = viewport.center - start;
    final mid = center.dx * along.dx + center.dy * along.dy;
    final radius = viewport.size.longestSide;
    final step = length / math.max(1, (length / 112).round());
    final first = math.max(0, ((mid - radius) / step).floor());
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (double d = (first + .5) * step; d < length && d < mid + radius; d += step) {
      final p = start + along * d;
      if (!viewport.contains(p)) continue;
      final shape = Path()..addPolygon([p - along * 2 + left * 2.5, p + along * 2,
        p - along * 2 - left * 2.5], false);
      canvas.drawPath(shape, paint..color = const Color(0xAA732923)..strokeWidth = 2.8);
      canvas.drawPath(shape, paint..color = const Color(0xEEFFFFFF)..strokeWidth = 1.4);
    }
  }

  String _composeLabelText(PipeSegmentModel seg, {required bool isFocused, required double bestLen}) {
    final base = seg.shortMapLabel;
    final includeLength = (isFocused || (camera.zoom >= 15.4 && bestLen >= 96.0)) &&
        !base.endsWith(' м') &&
        !base.endsWith(' м)');
    final withLen = includeLength
        ? '$base • ${PipeSegmentModel.formatLengthCompact(seg.effectiveLengthM)}'
        : base;
    return seg.isPendingSync ? '⏳ $withLen' : withLen;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bgPaint = Paint()
      ..color = (isDark ? const Color(0xFF0F172A) : Colors.white).withValues(alpha: 0.92)
      ..style = PaintingStyle.fill;

    final viewport = Rect.fromLTWH(-40, -40, size.width + 80, size.height + 80);
    final visibleBounds = camera.visibleBounds;
    final placedBoxes = <Rect>[];

    // Рисуем сначала выделенный/hover-участок (чтобы его подпись всегда имела приоритет), затем остальные
    final ordered = <PipeSegmentModel>[
      for (final s in segments)
        if (s.localUuid == selectedSegmentLocalUuid || s.localUuid == hoveredSegmentLocalUuid) s,
      for (final s in segments)
        if (s.localUuid != selectedSegmentLocalUuid && s.localUuid != hoveredSegmentLocalUuid) s,
    ];

    for (final seg in ordered) {
      if (seg.isDeleted || seg.coordinates.length < 2) continue;
      if (!seg.contour.matchesFilter(contourFilter)) continue;
      if (filterBoilerHouseId != null &&
          seg.boilerHouseId != null &&
          seg.boilerHouseId != filterBoilerHouseId) {
        continue;
      }
      if (onlySegmentUuids != null && !onlySegmentUuids!.contains(seg.localUuid)) {
        continue;
      }

      final isSelected = seg.localUuid == selectedSegmentLocalUuid;
      final isHovered = seg.localUuid == hoveredSegmentLocalUuid;
      final isFocused = isSelected || isHovered;
      if (!isFocused && camera.zoom < minZoom) {
        continue;
      }

      // Быстрое BBox-отсечение по camera.visibleBounds до проекций и TextPainter (60 FPS на Web)
      if (!segmentIntersectsBounds(seg.coordinates, visibleBounds)) {
        continue;
      }

      // Находим самое длинное видимое ребро сегмента на экране
      Offset? bestA;
      Offset? bestB;
      double bestLen = 0.0;
      for (int i = 0; i < seg.coordinates.length - 1; i++) {
        final pa = camera.latLngToScreenPoint(seg.coordinates[i]);
        final pb = camera.latLngToScreenPoint(seg.coordinates[i + 1]);
        final oa = Offset(pa.x, pa.y);
        final ob = Offset(pb.x, pb.y);
        final direction = flowDirections[seg.localUuid];
        if (colorMode == NetworkColorMode.supplyReturn && camera.zoom >= 17 &&
            !seg.isDraft && direction != null) {
          _paintFlow(canvas, viewport, oa, ob, seg, direction);
        }
        final mid = Offset((oa.dx + ob.dx) / 2, (oa.dy + ob.dy) / 2);
        if (!viewport.contains(mid)) continue;
        final len = (ob - oa).distance;
        if (len > bestLen) {
          bestLen = len;
          bestA = oa;
          bestB = ob;
        }
      }

      final minScreenEdge = camera.zoom >= 16.0 ? 66.0 : 84.0;
      if (bestA == null || bestB == null || (bestLen < minScreenEdge && !isFocused)) {
        continue;
      }

      final labelText = _composeLabelText(seg, isFocused: isFocused, bestLen: bestLen);
      final pipeColor = resolveNormalPipeColor(seg, colorMode);
      final tp = TextPainter(
        text: TextSpan(
          text: labelText,
          style: TextStyle(
            fontSize: isFocused ? 11.2 : 10.5,
            fontWeight: isFocused ? FontWeight.w800 : FontWeight.w600,
            color: isDark ? Colors.white : const Color(0xFF0F172A),
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();

      final pillWidth = tp.width + 20.0;
      final pillHeight = tp.height + 5.0;
      if (!isFocused && pillWidth + 6 > bestLen * 1.18) {
        tp.dispose();
        continue;
      }

      final mid = Offset((bestA.dx + bestB.dx) / 2, (bestA.dy + bestB.dy) / 2);
      double angle = math.atan2(bestB.dy - bestA.dy, bestB.dx - bestA.dx);
      if (angle > math.pi / 2) angle -= math.pi;
      if (angle < -math.pi / 2) angle += math.pi;

      // Ищем целиком видимое место по обеим сторонам трубы. Учитываем
      // поворот плашки и реальное смещение текста от оси участка.
      final along = Offset(math.cos(angle), math.sin(angle));
      final normal = Offset(-along.dy, along.dx);
      final available = math.max(0.0, (bestLen - pillWidth) / 2 - 4);
      final width = along.dx.abs() * pillWidth + along.dy.abs() * pillHeight;
      final height = along.dy.abs() * pillWidth + along.dx.abs() * pillHeight;
      final screen = Offset.zero & size;
      Offset? center;
      for (final delta in [0.0, if (available > 2) ...[available, -available]]) {
        for (final side in const [-1.0, 1.0]) {
          final point = mid + along * delta + normal * (side * (pillHeight / 2 + 6));
          final box = Rect.fromCenter(center: point, width: width, height: height).inflate(2);
          if (!screen.contains(box.topLeft) || !screen.contains(box.bottomRight) ||
              placedBoxes.any(box.overlaps) || (coversLabel?.call(box) ?? false)) {
            continue;
          }
          center = point;
          placedBoxes.add(box);
          break;
        }
        if (center != null) break;
      }
      if (center == null) {
        tp.dispose();
        continue;
      }

      final borderPaint = Paint()
        ..color = isFocused
            ? pipeColor
            : (isDark ? Colors.white : const Color(0xFF0F172A)).withValues(alpha: 0.3)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isFocused ? 1.4 : 0.85;
      final dotPaint = Paint()..color = pipeColor;

      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(angle);

      final pillRect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset.zero,
          width: pillWidth,
          height: pillHeight,
        ),
        const Radius.circular(6),
      );
      canvas.drawRRect(pillRect, bgPaint);
      canvas.drawRRect(pillRect, borderPaint);
      canvas.drawCircle(
        Offset(-pillWidth / 2 + 7.5, 0),
        3.2,
        dotPaint,
      );
      tp.paint(canvas, Offset(-pillWidth / 2 + 13.5, -tp.height / 2));
      tp.dispose();
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _PipeSegmentLabelsPainter old) =>
      old.camera != camera || old.segments != segments || old.flowDirections != flowDirections ||
      old.coversLabel != coversLabel ||
      old.filterBoilerHouseId != filterBoilerHouseId || old.contourFilter != contourFilter ||
      old.selectedSegmentLocalUuid != selectedSegmentLocalUuid ||
      old.hoveredSegmentLocalUuid != hoveredSegmentLocalUuid || old.onlySegmentUuids != onlySegmentUuids ||
      old.colorMode != colorMode || old.minZoom != minZoom || old.isDark != isDark;
}

/// Пульсирующий аварийный слой для сегментов с активным инцидентом (красный резерв).
class EmergencyPipePulseLayer extends StatefulWidget {
  final List<PipeSegmentModel> segments;
  final Set<int> emergencySegmentIds;
  final Map<int, String> emergencyColorStatuses;
  final int? filterBoilerHouseId;
  final PipeContour? contourFilter;
  final Set<String>? onlySegmentUuids;

  const EmergencyPipePulseLayer({
    super.key,
    required this.segments,
    required this.emergencySegmentIds,
    this.emergencyColorStatuses = const {},
    this.filterBoilerHouseId,
    this.contourFilter,
    this.onlySegmentUuids,
  });

  @override
  State<EmergencyPipePulseLayer> createState() => _EmergencyPipePulseLayerState();
}

class _EmergencyPipePulseLayerState extends State<EmergencyPipePulseLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.emergencySegmentIds.isEmpty) return const SizedBox.shrink();

    final emergencySegs = widget.segments.where((s) {
      if (s.isDeleted || s.coordinates.length < 2 || s.backendId == null) return false;
      if (!s.contour.matchesFilter(widget.contourFilter)) return false;
      if (!widget.emergencySegmentIds.contains(s.backendId)) return false;
      if (widget.filterBoilerHouseId != null &&
          s.boilerHouseId != null &&
          s.boilerHouseId != widget.filterBoilerHouseId) {
        return false;
      }
      if (widget.onlySegmentUuids != null &&
          !widget.onlySegmentUuids!.contains(s.localUuid)) {
        return false;
      }
      return true;
    }).toList();

    if (emergencySegs.isEmpty) return const SizedBox.shrink();

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          final polylines = <Polyline>[];
          for (final seg in emergencySegs) {
            final sev = widget.emergencyColorStatuses[seg.backendId!] ?? 'full';
            final baseColor = sev == 'partial'
                ? HeatingNetworkPalette.emergencyPartial
                : HeatingNetworkPalette.emergencyFull;
            final baseWidth = strokeWidthForDn(seg.dnSupplyMm);
            polylines.add(
              Polyline(
                points: seg.coordinates,
                color: baseColor.withValues(alpha: 0.22 + 0.36 * t),
                strokeWidth: baseWidth + 6.0 + 5.0 * t,
                strokeCap: StrokeCap.round,
                strokeJoin: StrokeJoin.round,
              ),
            );
          }
          return PolylineLayer(polylines: polylines);
        },
      ),
    );
  }
}

/// Быстрая проверка пересечения географического BBox полилинии с видимой областью карты.
/// Выполняется в O(N) по float-координатам до проекций и создания `TextPainter` (Flutter Web CanvasKit).
bool segmentIntersectsBounds(List<LatLng> coords, LatLngBounds bounds) {
  if (coords.isEmpty) return false;
  double minLat = coords.first.latitude;
  double maxLat = minLat;
  double minLon = coords.first.longitude;
  double maxLon = minLon;
  for (int i = 1; i < coords.length; i++) {
    final p = coords[i];
    if (p.latitude < minLat) minLat = p.latitude;
    if (p.latitude > maxLat) maxLat = p.latitude;
    if (p.longitude < minLon) minLon = p.longitude;
    if (p.longitude > maxLon) maxLon = p.longitude;
  }
  return maxLat >= bounds.south &&
      minLat <= bounds.north &&
      maxLon >= bounds.west &&
      minLon <= bounds.east;
}

/// Вычисляет геометрическую середину полилинии по длине дуги (в метрах).
LatLng? polylineMidpoint(List<LatLng> coords) {
  if (coords.isEmpty) return null;
  if (coords.length == 1) return coords.first;
  final totalLen = calculatePolylineLengthM(coords);
  if (totalLen <= 0.01) return coords[coords.length ~/ 2];
  final half = totalLen / 2.0;
  double acc = 0.0;
  for (int i = 0; i < coords.length - 1; i++) {
    final a = coords[i];
    final b = coords[i + 1];
    final segLen = haversineDistanceM(a, b);
    if (acc + segLen >= half && segLen > 0) {
      final frac = ((half - acc) / segLen).clamp(0.0, 1.0);
      return LatLng(
        a.latitude + (b.latitude - a.latitude) * frac,
        a.longitude + (b.longitude - a.longitude) * frac,
      );
    }
    acc += segLen;
  }
  return coords[coords.length ~/ 2];
}

/// Определяет точку маркера порыва на карте:
/// 1) точные `defectLatitude`/`defectLongitude` инцидента;
/// 2) середина аварийного сегмента;
/// 3) координаты аварийного узла / ТК.
LatLng? resolveIncidentDefectPoint(
  IncidentResponse incident,
  List<PipeSegmentModel> segments,
  List<NetworkNodeModel> nodes,
) {
  if (incident.defectLatitude != null && incident.defectLongitude != null) {
    return LatLng(incident.defectLatitude!, incident.defectLongitude!);
  }
  if (incident.pipeSegmentId != null) {
    for (final seg in segments) {
      if (!seg.isDeleted && seg.backendId == incident.pipeSegmentId) {
        return polylineMidpoint(seg.coordinates);
      }
    }
  }
  if (incident.networkNodeId != null) {
    for (final node in nodes) {
      if (!node.isDeleted && node.backendId == incident.networkNodeId) {
        return node.latLng;
      }
    }
  }
  return null;
}

/// Строит кликабельные красные/красно-оранжевые маркеры порывов на карте
/// для всех активных (не запланированных и не закрытых) инцидентов на сети.
List<Marker> buildEmergencyDefectMarkers({
  required List<IncidentResponse> activeIncidents,
  required List<PipeSegmentModel> segments,
  required List<NetworkNodeModel> nodes,
  required void Function(IncidentResponse incident) onTapDefect,
  int? filterBoilerHouseId,
  int? hoveredBoilerHouseId,
  Set<String> hoveredBoilerSegmentUuids = const {},
  Set<String> hoveredBoilerNodeUuids = const {},
}) {
  final segById = hoveredBoilerHouseId == null
      ? const <int, PipeSegmentModel>{}
      : {
          for (final s in segments)
            if (!s.isDeleted && s.backendId != null) s.backendId!: s,
        };
  final nodeById = hoveredBoilerHouseId == null
      ? const <int, NetworkNodeModel>{}
      : {
          for (final n in nodes)
            if (!n.isDeleted && n.backendId != null) n.backendId!: n,
        };
  final markers = <Marker>[];
  for (final inc in activeIncidents) {
    final st = inc.status;
    if (st != IncidentStatus.open && st != IncidentStatus.inProgress) continue;
    if (inc.isScheduled == true || !inc.isActiveNow) continue;
    if (inc.pipeSegmentId == null && inc.networkNodeId == null) continue;
    if (filterBoilerHouseId != null && inc.boilerHouseId != filterBoilerHouseId) {
      continue;
    }

    final pt = resolveIncidentDefectPoint(inc, segments, nodes);
    if (pt == null) continue;

    final color = inc.colorStatus == 'partial'
        ? HeatingNetworkPalette.emergencyPartial
        : HeatingNetworkPalette.emergencyFull;

    bool belongsToHovered = true;
    if (hoveredBoilerHouseId != null) {
      final seg = inc.pipeSegmentId != null ? segById[inc.pipeSegmentId!] : null;
      final node = inc.networkNodeId != null ? nodeById[inc.networkNodeId!] : null;
      belongsToHovered = inc.boilerHouseId == hoveredBoilerHouseId ||
          (seg != null && hoveredBoilerSegmentUuids.contains(seg.localUuid)) ||
          (node != null && hoveredBoilerNodeUuids.contains(node.localUuid));
    }

    final pinChild = Tooltip(
      message: 'Порыв: ${inc.title ?? "Инцидент #${inc.id}"}',
      child: GestureDetector(
        onTap: () => onTapDefect(inc),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.65),
                blurRadius: 10,
                spreadRadius: 1.5,
              ),
            ],
          ),
          child: const Icon(
            Icons.bolt_rounded,
            size: 19,
            color: Colors.white,
          ),
        ),
      ),
    );

    markers.add(
      Marker(
        key: ValueKey('defect_pin_${inc.id}'),
        point: pt,
        width: 36,
        height: 36,
        child: belongsToHovered ? pinChild : Opacity(opacity: 0.16, child: pinChild),
      ),
    );
  }
  return markers;
}

/// Строит компактные янтарно-жёлтые маркеры временных ремонтов (хомуты / латки / времянки ОЗП).
/// Строго НЕ красного цвета (`HeatingNetworkPalette.temporaryRepairClamp` = `#F59E0B`),
/// чтобы визуально не смешиваться с активными авариями (`#DC2626`).
/// Показывается на `zoom >= 13` при включённом слое `visible`.
List<Marker> buildTemporaryRepairMarkers({
  required List<IncidentResponse> incidents,
  required List<PipeSegmentModel> segments,
  required List<NetworkNodeModel> nodes,
  required double currentZoom,
  required void Function(IncidentResponse incident) onTapClamp,
  bool visible = true,
  int? filterBoilerHouseId,
  PipeContour? contourFilter,
  int? hoveredBoilerHouseId,
  Set<String> hoveredBoilerSegmentUuids = const {},
  Set<String> hoveredBoilerNodeUuids = const {},
}) {
  if (!visible || currentZoom < 13.0) return const [];

  final segById = <int, PipeSegmentModel>{
    for (final s in segments)
      if (!s.isDeleted && s.backendId != null) s.backendId!: s,
  };
  final nodeById = hoveredBoilerHouseId == null
      ? const <int, NetworkNodeModel>{}
      : {
          for (final n in nodes)
            if (!n.isDeleted && n.backendId != null) n.backendId!: n,
        };

  final markers = <Marker>[];
  for (final inc in incidents) {
    if (!inc.hasActiveTemporaryRepair) continue;
    if (filterBoilerHouseId != null && inc.boilerHouseId != filterBoilerHouseId) {
      continue;
    }
    final seg = inc.pipeSegmentId != null ? segById[inc.pipeSegmentId!] : null;
    if (contourFilter != null && seg != null && !seg.contour.matchesFilter(contourFilter)) {
      continue;
    }

    final pt = resolveIncidentDefectPoint(inc, segments, nodes);
    if (pt == null) continue;

    final repairType = TemporaryRepairType.fromWire(inc.temporaryRepairType);
    const clampColor = HeatingNetworkPalette.temporaryRepairClamp;

    bool belongsToHovered = true;
    if (hoveredBoilerHouseId != null) {
      final node = inc.networkNodeId != null ? nodeById[inc.networkNodeId!] : null;
      belongsToHovered = inc.boilerHouseId == hoveredBoilerHouseId ||
          (seg != null && hoveredBoilerSegmentUuids.contains(seg.localUuid)) ||
          (node != null && hoveredBoilerNodeUuids.contains(node.localUuid));
    }

    final badgeChild = Tooltip(
      message: '${repairType.title} (ОЗП): ${inc.title ?? "Инцидент #${inc.id}"}',
      child: GestureDetector(
        onTap: () => onTapClamp(inc),
        child: Container(
          key: ValueKey('temp_repair_badge_${inc.id}'),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: clampColor,
            border: Border.all(color: const Color(0xFF0F172A), width: 1.8),
            boxShadow: [
              BoxShadow(
                color: clampColor.withValues(alpha: 0.45),
                blurRadius: 6,
                spreadRadius: 0.5,
              ),
            ],
          ),
          child: const Icon(
            Icons.build_rounded,
            size: 15,
            color: Color(0xFF0F172A),
          ),
        ),
      ),
    );

    markers.add(
      Marker(
        key: ValueKey('temp_repair_pin_${inc.id}'),
        point: pt,
        width: 30,
        height: 30,
        child: belongsToHovered ? badgeChild : Opacity(opacity: 0.16, child: badgeChild),
      ),
    );
  }
  return markers;
}

/// Слой «Охранная зона 3 м» (по 3 м в каждую сторону от оси трассы = 6 м реальной ширины).
/// Включается вручную из легенды карты (по умолчанию выключен), рисуется на `zoom >= 15`
/// с BBox-отсечением `segmentIntersectsBounds` и точным пересчётом метров в экранные пиксели
/// по текущему зуму и `cos(lat)` (`metersToScreenPixels`).
class ProtectionZoneLayer extends StatelessWidget {
  final List<PipeSegmentModel> segments;
  final int? filterBoilerHouseId;
  final PipeContour? contourFilter;
  final double minZoom;

  const ProtectionZoneLayer({
    super.key,
    required this.segments,
    this.filterBoilerHouseId,
    this.contourFilter,
    this.minZoom = 15.0,
  });

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.maybeOf(context);
    if (camera == null || camera.zoom < minZoom || segments.isEmpty) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: CustomPaint(
        painter: _ProtectionZonePainter(
          camera: camera,
          segments: segments,
          filterBoilerHouseId: filterBoilerHouseId,
          contourFilter: contourFilter,
        ),
        size: Size(camera.size.x, camera.size.y),
      ),
    );
  }
}

class _ProtectionZonePainter extends CustomPainter {
  final MapCamera camera;
  final List<PipeSegmentModel> segments;
  final int? filterBoilerHouseId;
  final PipeContour? contourFilter;

  _ProtectionZonePainter({
    required this.camera,
    required this.segments,
    this.filterBoilerHouseId,
    this.contourFilter,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final visibleBounds = camera.visibleBounds;
    final zoneWidthPx = metersToScreenPixels(
      meters: 6.0, // 3 м влево + 3 м вправо от оси трассы
      latitudeDeg: camera.center.latitude,
      zoom: camera.zoom,
    );
    if (zoneWidthPx < 2.0) return;

    // Нейтральный бирюзово-серый полупрозрачный буфер (~0.18 opacity), строго БЕЗ красного
    final fillPaint = Paint()
      ..color = const Color(0xFF0F766E).withValues(alpha: 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = zoneWidthPx
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final edgePaint = Paint()
      ..color = const Color(0xFF0F766E).withValues(alpha: 0.34)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (final seg in segments) {
      if (seg.isDeleted || seg.coordinates.length < 2) continue;
      if (!seg.contour.matchesFilter(contourFilter)) continue;
      if (filterBoilerHouseId != null &&
          seg.boilerHouseId != null &&
          seg.boilerHouseId != filterBoilerHouseId) {
        continue;
      }
      if (!segmentIntersectsBounds(seg.coordinates, visibleBounds)) continue;

      final path = Path();
      for (int i = 0; i < seg.coordinates.length; i++) {
        final sp = camera.latLngToScreenPoint(seg.coordinates[i]);
        if (i == 0) {
          path.moveTo(sp.x, sp.y);
        } else {
          path.lineTo(sp.x, sp.y);
        }
      }
      canvas.drawPath(path, fillPaint);
      // Тонкая ось охранной зоны помогает глазу оценить границы при высоком зуме
      if (camera.zoom >= 17.0) {
        canvas.drawPath(path, edgePaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ProtectionZonePainter oldDelegate) => true;
}
