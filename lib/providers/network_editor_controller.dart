/// Стейт-машина интерактивного «Режима конструктора тепловых сетей»:
/// - прицел в центре экрана (iOS/Android) и прямой тап (Web/Desktop);
/// - магнитное прилипание (Snapping 20 pt) к узлам, котельным и домам;
/// - бесшовное продолжение трассы (`+ Продолжить трассу отсюда`) и шаблон предыдущего участка;
/// - правка вершин изгибов и инструмент «Ножницы» (разрез 1–2 точками на 2–3 сегмента);
/// - Optimistic UI сохранение в Drift + пакетная синхронизация через `SyncWorker`.
library;

import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:uuid/uuid.dart';

import '../database/offline_identity.dart';
import '../models/boiler_house_models.dart';
import '../models/heating_network_models.dart';
import '../models/location_models.dart';
import '../providers/connectivity_provider.dart';
import '../repositories/sync_repository.dart';
import '../services/heating_network_service.dart';
import '../services/realtime_event_bus.dart';
import '../services/sync_worker.dart';
import '../utils/heating_network_geometry.dart';
import '../utils/heating_network_styles.dart';

/// Режим ввода по умолчанию: на Web/Desktop с мышкой — прямой клик (`directTap`),
/// на мобильных узких экранах — центральный прицел (`centerCrosshair`).
AimInputMode defaultAimModeForPlatform({
  required bool isWeb,
  required TargetPlatform platform,
  required double screenWidth,
}) {
  final isDesktopPlatform = platform == TargetPlatform.macOS ||
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.linux;
  if (isWeb || isDesktopPlatform || screenWidth >= 760.0) {
    return AimInputMode.directTap;
  }
  return AimInputMode.centerCrosshair;
}

/// Активная «кисть» трубы при рисовании трассы — определяет цвет, толщину
/// и стартовые свойства каждого нового участка (меняется в 1 клик на панели).
class PipeBrushPreset {
  final int dnSupplyMm;
  final PipeMaterial material;
  final InsulationType insulationType;
  final LayingMethod layingMethod;
  final int pipeCount;

  const PipeBrushPreset({
    this.dnSupplyMm = 150,
    this.material = PipeMaterial.steelWelded,
    this.insulationType = InsulationType.ppuPe,
    this.layingMethod = LayingMethod.channelless,
    this.pipeCount = 2,
  });

  factory PipeBrushPreset.fromSegment(PipeSegmentModel seg) {
    return PipeBrushPreset(
      dnSupplyMm: seg.dnSupplyMm ?? 150,
      material: seg.material ?? PipeMaterial.steelWelded,
      insulationType: seg.insulationType ?? InsulationType.ppuPe,
      layingMethod: seg.layingMethod,
      pipeCount: seg.pipeCount,
    );
  }

  Color get previewColor => resolveNormalPipeColor(
        PipeSegmentModel(
          localUuid: 'brush-preview',
          startNodeLocalUuid: 'a',
          endNodeLocalUuid: 'b',
          coordinates: const [],
          calculatedLengthM: 0,
          dnSupplyMm: dnSupplyMm,
          material: material,
          insulationType: insulationType,
          layingMethod: layingMethod,
          pipeCount: pipeCount,
          isDraft: false,
        ),
        NetworkColorMode.material,
      );

  double get previewStrokeWidth => strokeWidthForDn(dnSupplyMm);

  String get shortLabel =>
      'Ду$dnSupplyMm • ${material.shortTitle} • ${insulationType.shortTitle}';

  PipeBrushPreset copyWith({
    int? dnSupplyMm,
    PipeMaterial? material,
    InsulationType? insulationType,
    LayingMethod? layingMethod,
    int? pipeCount,
  }) {
    return PipeBrushPreset(
      dnSupplyMm: dnSupplyMm ?? this.dnSupplyMm,
      material: material ?? this.material,
      insulationType: insulationType ?? this.insulationType,
      layingMethod: layingMethod ?? this.layingMethod,
      pipeCount: pipeCount ?? this.pipeCount,
    );
  }
}

/// Проверяет, принадлежат ли два узла одной компоненте связности графа
/// (нужно, чтобы отличать «Замкнуть кольцо» от обычного «Соединить»).
bool areNodesInSameComponent(
  String nodeUuidA,
  String nodeUuidB,
  List<PipeSegmentModel> segments,
) {
  if (nodeUuidA.isEmpty || nodeUuidB.isEmpty) return false;
  if (nodeUuidA == nodeUuidB) return true;

  final adj = <String, List<String>>{};
  for (final s in segments) {
    if (s.isDeleted) continue;
    final u = s.startNodeLocalUuid;
    final v = s.endNodeLocalUuid;
    if (u.isEmpty || v.isEmpty) continue;
    (adj[u] ??= []).add(v);
    (adj[v] ??= []).add(u);
  }

  final visited = <String>{nodeUuidA};
  final queue = Queue<String>()..add(nodeUuidA);
  while (queue.isNotEmpty) {
    final cur = queue.removeFirst();
    for (final nxt in adj[cur] ?? const <String>[]) {
      if (nxt == nodeUuidB) return true;
      if (visited.add(nxt)) queue.add(nxt);
    }
  }
  return false;
}

/// Определяет, разрешена ли hover-подсветка сегментов в обычном режиме просмотра карты.
/// Блокируется при перетаскивании карты (drag / зажатые кнопки), открытой мини-карточке,
/// открытом меню или активном конструкторе сетей, чтобы hover никогда не залипал.
bool shouldComputeSegmentHover({
  required bool isEditorActive,
  required bool isMenuOpen,
  required bool isDraggingMap,
  required int pointerButtons,
  required bool hasOpenMiniCard,
  required bool canReadNetwork,
}) {
  if (isEditorActive || isMenuOpen || isDraggingMap) return false;
  if (pointerButtons != 0) return false;
  if (hasOpenMiniCard) return false;
  return canReadNetwork;
}

/// Формирует понятную контекстную подсказку действия у курсора/магнита:
/// «Начать от Котельной», «Замкнуть кольцо к ТК-2», «Врезать тройник / замкнуть кольцо» и т.д.
String computeSnapActionHint({
  required SnapTarget snap,
  required bool hasDraftStart,
  NetworkNodeModel? startNode,
  SnapTarget? startSnap,
  required List<NetworkNodeModel> existingNodes,
  required List<PipeSegmentModel> existingSegments,
}) {
  if (!hasDraftStart) {
    return switch (snap.kind) {
      SnapTargetKind.boilerHouse => 'Начать от Котельной',
      SnapTargetKind.location => 'Начать от дома ${snap.label}',
      SnapTargetKind.node => 'Начать от ${snap.label}',
      SnapTargetKind.segmentEdge => 'Врезать тройник и начать ветку',
    };
  }

  String? resolvedStartUuid = startNode?.localUuid;
  if (resolvedStartUuid == null && startSnap?.boilerHouse != null && !startSnap!.isWallEntry) {
    for (final n in existingNodes) {
      if (!n.isDeleted &&
          n.nodeType == NetworkNodeType.boilerHouse &&
          n.boilerHouseId == startSnap.boilerHouse!.id) {
        resolvedStartUuid = n.localUuid;
        break;
      }
    }
  } else if (resolvedStartUuid == null && startSnap?.node != null) {
    resolvedStartUuid = startSnap!.node!.localUuid;
  } else if (resolvedStartUuid == null &&
      startSnap?.kind == SnapTargetKind.segmentEdge &&
      startSnap?.segment != null) {
    resolvedStartUuid = startSnap!.segment!.startNodeLocalUuid;
  }

  switch (snap.kind) {
    case SnapTargetKind.boilerHouse:
      return 'Замкнуть на Котельную';
    case SnapTargetKind.location:
      return 'Подключить к дому ${snap.label}';
    case SnapTargetKind.segmentEdge:
      return 'Врезать тройник / замкнуть кольцо';
    case SnapTargetKind.node:
      final targetUuid = snap.node?.localUuid;
      if (resolvedStartUuid != null &&
          targetUuid != null &&
          resolvedStartUuid != targetUuid &&
          areNodesInSameComponent(resolvedStartUuid, targetUuid, existingSegments)) {
        return 'Замкнуть кольцо к ${snap.label}';
      }
      return 'Соединить с ${snap.label}';
  }
}

enum NetworkEditorTool {
  idle('Выбор'),
  drawSegment('Проложить участок'),
  placeChamber('Добавить ТК'),
  editVertices('Правка углов'),
  splitScissors('Ножницы'),
  drawBoilerBuilding('3D-котельная'),
  drawHouseBuilding('3D-дом');

  final String title;
  const NetworkEditorTool(this.title);
}

enum AimInputMode {
  centerCrosshair('Прицел'),
  directTap('Клик');

  final String title;
  const AimInputMode(this.title);
}

enum BuildingDrawingMode { rectangle, polygon }

typedef BuildingSnapshot = ({
  List<LatLng> points,
  bool closed,
  double height,
  int floors,
  HouseBuildingKind kind,
  BuildingDrawingMode mode,
});

/// Для начальной точки трассы сохраняем также привязку к узлу или
/// отложенную врезку. Redo первого шага должен восстановить её целиком.
typedef VertexSnapshot = ({List<LatLng> points, NetworkNodeModel? node, SnapTarget? snap});

class NetworkEditorState {
  static const maxBuildingWalls = 512;
  final bool isActive;
  final NetworkEditorTool tool;
  final AimInputMode aimMode;
  final NetworkNodeModel? startNode;
  final SnapTarget? startSnap;
  final List<LatLng> draftPoints;
  final LatLng? aimCoordinate;
  final SnapTarget? currentSnap;
  final PipeSegmentModel? editingSegment;
  final List<LatLng> editingVertices;
  final List<VertexSnapshot> vertexUndoStack;
  final List<VertexSnapshot> vertexRedoStack;
  final List<BuildingSnapshot> buildingUndoStack;
  final List<BuildingSnapshot> buildingRedoStack;
  final BuildingDrawingMode buildingMode;
  final int? _houseFloors;
  int get draftHouseFloors => _houseFloors ?? (draftBuildingHeightM / 3).round().clamp(1, 25);
  bool get isDraftRectangle => buildingMode == BuildingDrawingMode.rectangle;
  double get maxBuildingHeightM => tool == NetworkEditorTool.drawHouseBuilding ? 75 : 35;
  final List<LatLng> scissorsCuts;
  final PipeSegmentModel? lastSavedTemplate;
  final PipeBrushPreset activeBrush;
  final bool hideSchematicLines;
  final bool orthoSnapEnabled;
  final int? activeOrthoAngleDeg;
  final bool showBrushPicker;
  final String? snapActionHint;
  final List<LatLng> draftBuildingPoints;
  final double draftBuildingHeightM;
  final bool isBuildingContourClosed;
  final HouseBuildingKind draftHouseKind;
  final int? editingBuildingBoilerHouseId;
  final String? editingBuildingBoilerHouseTitle;
  final int? editingBuildingHouseId;
  final String? editingBuildingHouseTitle;
  final bool isSaving;
  final String? errorMessage;

  const NetworkEditorState({
    this.isActive = false,
    this.tool = NetworkEditorTool.idle,
    this.aimMode = AimInputMode.directTap,
    this.startNode,
    this.startSnap,
    this.draftPoints = const [],
    this.aimCoordinate,
    this.currentSnap,
    this.editingSegment,
    this.editingVertices = const [],
    this.vertexUndoStack = const [],
    this.vertexRedoStack = const [],
    this.buildingUndoStack = const [],
    this.buildingRedoStack = const [],
    this.buildingMode = BuildingDrawingMode.rectangle,
    int? draftHouseFloors,
    this.scissorsCuts = const [],
    this.lastSavedTemplate,
    this.activeBrush = const PipeBrushPreset(),
    this.hideSchematicLines = false,
    this.orthoSnapEnabled = false,
    this.activeOrthoAngleDeg,
    this.showBrushPicker = false,
    this.snapActionHint,
    this.draftBuildingPoints = const [],
    this.draftBuildingHeightM = kDefaultBoilerBuildingHeightM,
    this.isBuildingContourClosed = false,
    this.draftHouseKind = HouseBuildingKind.mkd,
    this.editingBuildingBoilerHouseId,
    this.editingBuildingBoilerHouseTitle,
    this.editingBuildingHouseId,
    this.editingBuildingHouseTitle,
    this.isSaving = false,
    this.errorMessage,
  }) : _houseFloors = draftHouseFloors;

  /// Живая длина рисуемого участка (включая резиновый хвост к курсору/прицелу).
  double get liveDraftLengthM {
    if (draftPoints.isEmpty) return 0.0;
    final pts = <LatLng>[...draftPoints];
    if (tool == NetworkEditorTool.drawSegment && aimCoordinate != null) {
      pts.add(aimCoordinate!);
    }
    if (pts.length < 2) return 0.0;
    return calculatePolylineLengthM(pts);
  }

  /// Длина последнего «резинового» отрезка от последней точки до курсора/прицела (для бейджа `42 м`).
  double get trailingRubberSegmentLengthM {
    if (tool != NetworkEditorTool.drawSegment || draftPoints.isEmpty || aimCoordinate == null) {
      return 0.0;
    }
    return haversineDistanceM(draftPoints.last, aimCoordinate!);
  }

  /// Протяжённость зафиксированных вершин без резинового хвоста.
  double get committedDraftLengthM =>
      draftPoints.length < 2 ? 0.0 : calculatePolylineLengthM(draftPoints);

  bool get isDrawingAny3DBuilding =>
      tool == NetworkEditorTool.drawBoilerBuilding || tool == NetworkEditorTool.drawHouseBuilding;

  bool get canUndo {
    if (isDrawingAny3DBuilding) return buildingUndoStack.isNotEmpty;
    if (tool == NetworkEditorTool.drawSegment) return draftPoints.isNotEmpty;
    if (tool == NetworkEditorTool.splitScissors) return scissorsCuts.isNotEmpty;
    return tool == NetworkEditorTool.editVertices && vertexUndoStack.isNotEmpty;
  }

  bool get canRedo =>
      isDrawingAny3DBuilding ? buildingRedoStack.isNotEmpty : vertexRedoStack.isNotEmpty;

  BuildingSnapshot get buildingSnapshot => (
    points: draftBuildingPoints,
    closed: isBuildingContourClosed,
    height: draftBuildingHeightM,
    floors: draftHouseFloors,
    kind: draftHouseKind,
    mode: buildingMode,
  );

  VertexSnapshot get vertexSnapshot => (
    points: switch (tool) {
      NetworkEditorTool.editVertices => editingVertices,
      NetworkEditorTool.splitScissors => scissorsCuts,
      _ => draftPoints,
    },
    node: startNode,
    snap: startSnap,
  );

  BuildingRectangle? get previewRectangle {
    final pts = draftBuildingPoints;
    if (!isDraftRectangle || isBuildingContourClosed || pts.length != 2 || aimCoordinate == null) {
      return null;
    }
    return buildRotatedRectangleFrom3Points(pts.first, pts.last, aimCoordinate!);
  }

  List<LatLng> get previewBuildingPoints {
    final pts = draftBuildingPoints;
    if (isBuildingContourClosed || aimCoordinate == null || pts.isEmpty) return pts;
    return previewRectangle?.points ??
        (haversineDistanceM(pts.last, aimCoordinate!) >= 0.2 ? [...pts, aimCoordinate!] : pts);
  }

  double get liveDraftBuildingAreaM2 =>
      isDrawingAny3DBuilding ? polygonAreaM2(previewBuildingPoints) : 0;

  bool get hasInvalidBuildingEdges =>
      draftBuildingPoints.length >= 3 &&
      detectPolygonSelfIntersections(draftBuildingPoints).isNotEmpty;

  bool get canSaveBuilding =>
      isDrawingAny3DBuilding &&
      !isSaving &&
      draftBuildingPoints.length >= 3 &&
      draftBuildingPoints.length <= maxBuildingWalls &&
      draftBuildingPoints.every((p) => p.latitude.abs() <= 90 && p.longitude.abs() <= 180) &&
      !hasInvalidBuildingEdges &&
      polygonAreaM2(draftBuildingPoints) > 0.01;

  /// Предпросмотр разреза «Ножницами» (показывает длину вырезаемого среднего куска при 2 точках).
  SplitPolylineResult? get scissorsPreview {
    if (tool != NetworkEditorTool.splitScissors ||
        editingSegment == null ||
        scissorsCuts.isEmpty) {
      return null;
    }
    try {
      return splitPolylineAtPoints(editingSegment!.coordinates, scissorsCuts);
    } catch (_) {
      return null;
    }
  }

  NetworkEditorState copyWith({
    bool? isActive,
    NetworkEditorTool? tool,
    AimInputMode? aimMode,
    NetworkNodeModel? startNode,
    bool clearStartNode = false,
    SnapTarget? startSnap,
    bool clearStartSnap = false,
    List<LatLng>? draftPoints,
    LatLng? aimCoordinate,
    bool clearAimCoordinate = false,
    SnapTarget? currentSnap,
    bool clearCurrentSnap = false,
    PipeSegmentModel? editingSegment,
    bool clearEditingSegment = false,
    List<LatLng>? editingVertices,
    List<VertexSnapshot>? vertexUndoStack,
    List<VertexSnapshot>? vertexRedoStack,
    List<BuildingSnapshot>? buildingUndoStack,
    List<BuildingSnapshot>? buildingRedoStack,
    BuildingDrawingMode? buildingMode,
    int? draftHouseFloors,
    bool clearHistory = false,
    List<LatLng>? scissorsCuts,
    PipeSegmentModel? lastSavedTemplate,
    PipeBrushPreset? activeBrush,
    bool? hideSchematicLines,
    bool? orthoSnapEnabled,
    int? activeOrthoAngleDeg,
    bool clearActiveOrthoAngle = false,
    bool? showBrushPicker,
    String? snapActionHint,
    bool clearSnapActionHint = false,
    List<LatLng>? draftBuildingPoints,
    double? draftBuildingHeightM,
    bool? isBuildingContourClosed,
    HouseBuildingKind? draftHouseKind,
    int? editingBuildingBoilerHouseId,
    bool clearEditingBuildingBoilerHouse = false,
    String? editingBuildingBoilerHouseTitle,
    int? editingBuildingHouseId,
    bool clearEditingBuildingHouse = false,
    String? editingBuildingHouseTitle,
    bool? isSaving,
    String? errorMessage,
    bool clearError = false,
  }) {
    return NetworkEditorState(
      isActive: isActive ?? this.isActive,
      tool: tool ?? this.tool,
      aimMode: aimMode ?? this.aimMode,
      startNode: clearStartNode ? null : (startNode ?? this.startNode),
      startSnap: clearStartSnap ? null : (startSnap ?? this.startSnap),
      draftPoints: draftPoints ?? this.draftPoints,
      aimCoordinate: clearAimCoordinate ? null : (aimCoordinate ?? this.aimCoordinate),
      currentSnap: clearCurrentSnap ? null : (currentSnap ?? this.currentSnap),
      editingSegment: clearEditingSegment ? null : (editingSegment ?? this.editingSegment),
      editingVertices: editingVertices ?? this.editingVertices,
      vertexUndoStack: clearHistory ? const [] : vertexUndoStack ?? this.vertexUndoStack,
      vertexRedoStack: clearHistory ? const [] : vertexRedoStack ?? this.vertexRedoStack,
      buildingUndoStack: clearHistory ? const [] : buildingUndoStack ?? this.buildingUndoStack,
      buildingRedoStack: clearHistory ? const [] : buildingRedoStack ?? this.buildingRedoStack,
      buildingMode: buildingMode ?? this.buildingMode,
      draftHouseFloors: draftHouseFloors ?? (draftBuildingHeightM == null ? _houseFloors : null),
      scissorsCuts: scissorsCuts ?? this.scissorsCuts,
      lastSavedTemplate: lastSavedTemplate ?? this.lastSavedTemplate,
      activeBrush: activeBrush ?? this.activeBrush,
      hideSchematicLines: hideSchematicLines ?? this.hideSchematicLines,
      orthoSnapEnabled: orthoSnapEnabled ?? this.orthoSnapEnabled,
      activeOrthoAngleDeg: clearActiveOrthoAngle
          ? null
          : (activeOrthoAngleDeg ?? this.activeOrthoAngleDeg),
      showBrushPicker: showBrushPicker ?? this.showBrushPicker,
      snapActionHint: clearSnapActionHint ? null : (snapActionHint ?? this.snapActionHint),
      draftBuildingPoints: draftBuildingPoints ?? this.draftBuildingPoints,
      draftBuildingHeightM: draftBuildingHeightM ?? this.draftBuildingHeightM,
      isBuildingContourClosed: isBuildingContourClosed ?? this.isBuildingContourClosed,
      draftHouseKind: draftHouseKind ?? this.draftHouseKind,
      editingBuildingBoilerHouseId: clearEditingBuildingBoilerHouse
          ? null
          : (editingBuildingBoilerHouseId ?? this.editingBuildingBoilerHouseId),
      editingBuildingBoilerHouseTitle: clearEditingBuildingBoilerHouse
          ? null
          : (editingBuildingBoilerHouseTitle ?? this.editingBuildingBoilerHouseTitle),
      editingBuildingHouseId: clearEditingBuildingHouse
          ? null
          : (editingBuildingHouseId ?? this.editingBuildingHouseId),
      editingBuildingHouseTitle: clearEditingBuildingHouse
          ? null
          : (editingBuildingHouseTitle ?? this.editingBuildingHouseTitle),
      isSaving: isSaving ?? this.isSaving,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Отложенная врезка тройника в середину существующего участка:
/// выполняется ТОЛЬКО при реальном сохранении новой ветки (при Esc / Сброс / Отмене шторки
/// старая труба остаётся нетронутой, без «мусорного» узла-разреза).
class PendingEdgeCut {
  final PipeSegmentModel segment;
  final LatLng cutPoint;

  const PendingEdgeCut({
    required this.segment,
    required this.cutPoint,
  });
}

class SegmentDraftResult {
  final NetworkNodeModel startNode;
  final NetworkNodeModel endNode;
  final PipeSegmentModel segment;
  final List<NetworkNodeModel> newlyCreatedNodes;
  final PendingEdgeCut? pendingStartEdgeCut;

  const SegmentDraftResult({
    required this.startNode,
    required this.endNode,
    required this.segment,
    required this.newlyCreatedNodes,
    this.pendingStartEdgeCut,
  });
}

class NetworkEditorController extends Notifier<NetworkEditorState> {
  static const _uuid = Uuid();

  // Riverpod сохраняет экземпляр Notifier при смене зависимости. Запрос
  // прежнего сотрудника не должен продолжать правку в следующей сессии.
  int _session = 0;

  @override
  NetworkEditorState build() {
    ref.watch(offlineIdentityProvider);
    final session = _session;
    ref.onDispose(() => _session++);
    endInteractiveDrag();
    final events = ref.read(realtimeEventBusProvider).onEntitiesCoalesced(
      const {'network_node', 'pipe_segment', 'heating_network', 'system'},
    ).listen((_) async {
      final original = state.editingSegment;
      if (original == null || state.isSaving) return;
      try {
        final current = await _currentGeometry(original);
        if (session != _session || state.isSaving || !identical(state.editingSegment, original)) return;
        // Обновляем свойства, не заменяя вершины и точки разреза из черновика.
        state = state.copyWith(editingSegment: current);
      } catch (e) {
        if (session != _session || state.isSaving || !identical(state.editingSegment, original)) return;
        state = state.copyWith(errorMessage: _editError(e));
      }
    });
    ref.onDispose(events.cancel);
    return const NetworkEditorState();
  }

  static String _editError(Object error) =>
      error is StateError ? error.message : 'Не удалось проверить участок. Повторите попытку.';

  // Повторяем проверку непосредственно перед записью. Событие может ещё
  // ждать обработки, а после Undo в редакторе остаётся прежний снимок.
  Future<PipeSegmentModel> _currentGeometry(PipeSegmentModel original) async {
    final current = await ref.read(syncRepositoryProvider).activeSegment(original.localUuid);
    if (current == null || current.isDeleted ||
        (original.backendId != null && original.backendId != current.backendId)) {
      throw StateError('Участок удалён или недоступен. Обновите карту.');
    }
    if (original.startNodeLocalUuid != current.startNodeLocalUuid ||
        original.endNodeLocalUuid != current.endNodeLocalUuid ||
        !listEquals(original.coordinates, current.coordinates)) {
      throw StateError('Трасса изменилась на другом устройстве. Откройте участок заново.');
    }
    return current;
  }

  NetworkEditorState? _dragStart;
  bool _dragRecorded = false;

  /// Снимок делается при захвате. В историю попадает при первом движении,
  /// чтобы простой клик не создавал пустой шаг и не стирал Redo.
  void beginInteractiveDrag() {
    _dragStart = state;
    _dragRecorded = false;
  }

  void endInteractiveDrag() {
    _dragStart = null;
    _dragRecorded = false;
  }

  List<T> _push<T>(List<T> stack, T value) => [
    if (stack.length < 100) ...stack else ...stack.skip(1),
    value,
  ];

  void _change(NetworkEditorState next) {
    if (_dragStart != null && _dragStart!.tool != state.tool) endInteractiveDrag();
    final before = _dragStart ?? state;
    if (_dragRecorded) {
      state = next;
      return;
    }
    _dragRecorded = _dragStart != null;
    state = next.isDrawingAny3DBuilding
        ? next.copyWith(
            buildingUndoStack: _push(state.buildingUndoStack, before.buildingSnapshot),
            buildingRedoStack: const [],
          )
        : next.copyWith(
            vertexUndoStack: _push(state.vertexUndoStack, before.vertexSnapshot),
            vertexRedoStack: const [],
          );
  }

  /// Горячие клавиши карты не должны перехватывать ввод текста.
  bool handleShortcut(KeyEvent event) {
    if (event is! KeyDownEvent || !state.isActive || state.isSaving) return false;
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus?.widget is EditableText ||
        focus?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed) return false;
    if (keyboard.isMetaPressed || keyboard.isControlPressed) {
      if (event.logicalKey != LogicalKeyboardKey.keyZ &&
          event.physicalKey != PhysicalKeyboardKey.keyZ) {
        return false;
      }
      if (keyboard.isShiftPressed) {
        redoLastStep();
      } else {
        undoLastStep();
      }
      return true;
    }
    if ((event.logicalKey == LogicalKeyboardKey.keyQ ||
            event.physicalKey == PhysicalKeyboardKey.keyQ) &&
        state.isDrawingAny3DBuilding &&
        state.isBuildingContourClosed) {
      orthogonalizeBuilding();
      return true;
    }
    return false;
  }

  void enterEditor({AimInputMode? initialAimMode}) {
    endInteractiveDrag();
    state = NetworkEditorState(
      isActive: true,
      tool: NetworkEditorTool.drawSegment,
      aimMode: initialAimMode ?? state.aimMode,
      lastSavedTemplate: state.lastSavedTemplate,
      activeBrush: state.activeBrush,
      hideSchematicLines: state.hideSchematicLines,
      // По умолчанию свободное рисование («магнитное лассо»); 90°/45° включается вручную или Shift.
      orthoSnapEnabled: false,
    );
  }

  void exitEditor() {
    endInteractiveDrag();
    state = NetworkEditorState(
      isActive: false,
      tool: NetworkEditorTool.idle,
      aimMode: state.aimMode,
      lastSavedTemplate: state.lastSavedTemplate,
      activeBrush: state.activeBrush,
      hideSchematicLines: false,
      orthoSnapEnabled: false,
    );
  }

  /// Переключает режим «Ровные углы (90°/45°)».
  void toggleOrthoSnap([bool? force]) {
    final next = force ?? !state.orthoSnapEnabled;
    state = state.copyWith(
      orthoSnapEnabled: next,
      clearActiveOrthoAngle: !next,
    );
  }

  /// Запускает конструктор и сразу ставит стартовую точку от выбранной котельной
  /// (используется кнопкой «Проложить реальную трассу» на старой схематической линии).
  void startFromBoilerHouse(
    BoilerHouseResponse boilerHouse, {
    required List<NetworkNodeModel> existingNodes,
    LatLng? exitPoint,
    AimInputMode? initialAimMode,
  }) {
    final bhPt = exitPoint ?? LatLng(boilerHouse.latitude, boilerHouse.longitude);
    final bhSnap = SnapTarget(
      kind: SnapTargetKind.boilerHouse,
      point: bhPt,
      distancePx: 0,
      label: boilerHouse.address,
      boilerHouse: boilerHouse,
      isWallEntry: exitPoint != null,
    );
    final existingBhNode = _existingSnapNode(existingNodes, bhSnap);
    endInteractiveDrag();
    state = NetworkEditorState(
      isActive: true,
      tool: NetworkEditorTool.drawSegment,
      aimMode: initialAimMode ?? state.aimMode,
      startNode: existingBhNode,
      startSnap: existingBhNode == null ? bhSnap : null,
      draftPoints: [existingBhNode?.latLng ?? bhPt],
      lastSavedTemplate: state.lastSavedTemplate,
      activeBrush: state.activeBrush,
      hideSchematicLines: true,
      orthoSnapEnabled: false,
    );
  }

  void setActiveBrush(PipeBrushPreset brush, {bool closePicker = false}) {
    state = state.copyWith(
      activeBrush: brush,
      showBrushPicker: closePicker ? false : state.showBrushPicker,
    );
  }

  void toggleBrushPicker([bool? force]) {
    state = state.copyWith(showBrushPicker: force ?? !state.showBrushPicker);
  }

  void toggleHideSchematicLines() {
    state = state.copyWith(hideSchematicLines: !state.hideSchematicLines);
  }

  /// Отменяет текущую незавершённую цепочку (`Esc` / кнопка сброса) без выхода из конструктора.
  void cancelCurrentChain() {
    endInteractiveDrag();
    if (state.draftBuildingPoints.isNotEmpty) {
      state = state.copyWith(
        clearHistory: true,
        draftBuildingPoints: const [],
        isBuildingContourClosed: false,
        clearAimCoordinate: true,
        clearActiveOrthoAngle: true,
        clearError: true,
      );
      return;
    }
    if (state.draftPoints.isNotEmpty || state.scissorsCuts.isNotEmpty) {
      state = state.copyWith(
        clearHistory: true,
        draftPoints: const [],
        clearStartNode: true,
        clearStartSnap: true,
        clearCurrentSnap: true,
        clearSnapActionHint: true,
        showBrushPicker: false,
        scissorsCuts: const [],
        clearError: true,
      );
    } else if (state.tool == NetworkEditorTool.editVertices) {
      state = state.copyWith(
        tool: NetworkEditorTool.drawSegment,
        clearEditingSegment: true,
        editingVertices: const [],
        clearHistory: true,
        showBrushPicker: false,
        clearError: true,
      );
    }
  }

  void clearAimCursor() {
    if (state.aimCoordinate == null &&
        state.currentSnap == null &&
        state.activeOrthoAngleDeg == null) {
      return;
    }
    state = state.copyWith(
      clearAimCoordinate: true,
      clearCurrentSnap: true,
      clearSnapActionHint: true,
      clearActiveOrthoAngle: true,
    );
  }

  void setTool(NetworkEditorTool tool) {
    if (state.tool == tool) return;
    endInteractiveDrag();
    state = state.copyWith(
      buildingMode: BuildingDrawingMode.rectangle,
      clearAimCoordinate: true,
      tool: tool,
      clearStartNode: true,
      clearStartSnap: true,
      draftPoints: const [],
      draftBuildingPoints: const [],
      isBuildingContourClosed: false,
      clearEditingBuildingBoilerHouse: tool != NetworkEditorTool.drawBoilerBuilding,
      clearEditingBuildingHouse: tool != NetworkEditorTool.drawHouseBuilding,
      draftBuildingHeightM: tool == NetworkEditorTool.drawHouseBuilding
          ? (state.draftHouseKind == HouseBuildingKind.privateHouse ? 5.5 : 12.0)
          : (tool == NetworkEditorTool.drawBoilerBuilding ? kDefaultBoilerBuildingHeightM : null),
      clearEditingSegment: tool != NetworkEditorTool.editVertices &&
          tool != NetworkEditorTool.splitScissors,
      editingVertices: const [],
      clearHistory: true,
      scissorsCuts: const [],
      clearCurrentSnap: true,
      clearSnapActionHint: true,
      orthoSnapEnabled: false,
      clearActiveOrthoAngle: true,
      clearError: true,
    );
  }

  /// Запускает режим рисования/подгонки 3D-здания котельной (новой или для существующей `forBoilerHouseId`).
  void startDrawBoilerBuilding({
    int? forBoilerHouseId,
    String? boilerHouseTitle,
    List<LatLng>? initialPoints,
    double? initialHeightM,
    AimInputMode? initialAimMode,
  }) {
    endInteractiveDrag();
    state = NetworkEditorState(
      isActive: true,
      tool: NetworkEditorTool.drawBoilerBuilding,
      aimMode: initialAimMode ?? state.aimMode,
      lastSavedTemplate: state.lastSavedTemplate,
      activeBrush: state.activeBrush,
      hideSchematicLines: state.hideSchematicLines,
      // Свободные углы по умолчанию, чтобы можно было обводить здания под любым поворотом улицы.
      orthoSnapEnabled: false,
      buildingMode: initialPoints != null && initialPoints.isNotEmpty
          ? BuildingDrawingMode.polygon
          : BuildingDrawingMode.rectangle,
      draftBuildingPoints: initialPoints != null ? List<LatLng>.from(initialPoints) : const [],
      draftBuildingHeightM: (initialHeightM ?? kDefaultBoilerBuildingHeightM).clamp(3.0, 35.0),
      isBuildingContourClosed: initialPoints != null && initialPoints.length >= 3,
      editingBuildingBoilerHouseId: forBoilerHouseId,
      editingBuildingBoilerHouseTitle: boilerHouseTitle,
    );
  }

  /// Запускает режим рисования/подгонки 3D-здания жилого дома (МКД или частного дома) — 1-в-1 как у котельной.
  void startDrawHouseBuilding({
    int? forHouseId,
    String? houseTitle,
    int? initialFloors,
    HouseBuildingKind initialKind = HouseBuildingKind.mkd,
    List<LatLng>? initialPoints,
    double? initialHeightM,
    AimInputMode? initialAimMode,
  }) {
    final floors = initialFloors != null && initialFloors > 0 ? initialFloors.clamp(1, 25) : null;
    final defaultH = floors != null
        ? floors * 3.0
        : initialKind == HouseBuildingKind.privateHouse
        ? 5.5
        : 12.0;
    endInteractiveDrag();
    state = NetworkEditorState(
      isActive: true,
      tool: NetworkEditorTool.drawHouseBuilding,
      aimMode: initialAimMode ?? state.aimMode,
      lastSavedTemplate: state.lastSavedTemplate,
      activeBrush: state.activeBrush,
      hideSchematicLines: state.hideSchematicLines,
      orthoSnapEnabled: false,
      buildingMode: initialPoints != null && initialPoints.isNotEmpty
          ? BuildingDrawingMode.polygon
          : BuildingDrawingMode.rectangle,
      draftBuildingPoints: initialPoints != null ? List<LatLng>.from(initialPoints) : const [],
      draftBuildingHeightM: (initialHeightM ?? defaultH).clamp(3.0, 75.0),
      draftHouseFloors: floors,
      isBuildingContourClosed: initialPoints != null && initialPoints.length >= 3,
      draftHouseKind: initialKind,
      editingBuildingHouseId: forHouseId,
      editingBuildingHouseTitle: houseTitle,
    );
  }

  void setDraftHouseKind(HouseBuildingKind kind) {
    if (state.draftHouseKind == kind) return;
    final height = state.draftBuildingHeightM;
    _change(
      state.copyWith(
        draftHouseKind: kind,
        draftBuildingHeightM: kind == HouseBuildingKind.privateHouse && height >= 9.0
            ? 5.5
            : kind == HouseBuildingKind.mkd && height <= 7.0
            ? 12.0
            : height,
      ),
    );
  }

  void setBuildingMode(BuildingDrawingMode mode) {
    if (mode == state.buildingMode || state.isBuildingContourClosed) return;
    // Старая произвольная ломаная остаётся доступна через Undo.
    final restart = mode == BuildingDrawingMode.rectangle && state.draftBuildingPoints.length > 2;
    _change(
      state.copyWith(
        buildingMode: mode,
        draftBuildingPoints: restart ? const [] : null,
        clearError: true,
      ),
    );
  }

  void setDraftBuildingPolygon(List<LatLng> points, {double? heightM}) {
    if (!state.isDrawingAny3DBuilding) return;
    _change(
      state.copyWith(
        buildingMode: BuildingDrawingMode.polygon,
        draftBuildingPoints: List.of(points),
        draftBuildingHeightM: heightM?.clamp(3.0, state.maxBuildingHeightM),
        isBuildingContourClosed: points.length >= 3,
        clearAimCoordinate: true,
        clearActiveOrthoAngle: true,
        clearError: true,
      ),
    );
  }

  void _updateContour(List<LatLng> next) {
    if (identical(next, state.draftBuildingPoints)) return;
    _change(state.copyWith(draftBuildingPoints: next, clearError: true));
  }

  void moveBuildingVertex(int index, LatLng newPos) {
    if (index < 0 || index >= state.draftBuildingPoints.length) return;
    if (state.draftBuildingPoints[index] == newPos) return;
    _updateContour(List.of(state.draftBuildingPoints)..[index] = newPos);
  }

  bool _canAppendWall() {
    if (state.draftBuildingPoints.length < NetworkEditorState.maxBuildingWalls) return true;
    state = state.copyWith(
      errorMessage: 'В контуре допускается до ${NetworkEditorState.maxBuildingWalls} стен',
    );
    return false;
  }

  void insertBuildingVertex(int afterIndex, LatLng pos) {
    if (afterIndex < 0 || afterIndex >= state.draftBuildingPoints.length) return;
    if (!_canAppendWall()) return;
    _updateContour(List.of(state.draftBuildingPoints)..insert(afterIndex + 1, pos));
  }

  void removeBuildingVertex(int index) {
    if (state.draftBuildingPoints.length <= 3) return;
    if (index < 0 || index >= state.draftBuildingPoints.length) return;
    _updateContour(List.of(state.draftBuildingPoints)..removeAt(index));
  }

  void translateBuilding(double dLat, double dLon) {
    if (state.draftBuildingPoints.isEmpty || (dLat == 0 && dLon == 0)) return;
    _updateContour([
      for (final p in state.draftBuildingPoints) LatLng(p.latitude + dLat, p.longitude + dLon),
    ]);
  }

  void rotateBuilding(double radians) {
    if (!state.isBuildingContourClosed) return;
    _updateContour(
      rotateBuildingPolygon(_dragStart?.draftBuildingPoints ?? state.draftBuildingPoints, radians),
    );
  }

  void slideWall(int index, double dLat, double dLon) {
    if (!state.isBuildingContourClosed) return;
    _updateContour(
      slideBuildingWall(
        _dragStart?.draftBuildingPoints ?? state.draftBuildingPoints,
        index,
        dLat,
        dLon,
      ),
    );
  }

  void orthogonalizeBuilding() {
    if (!state.isBuildingContourClosed) return;
    _updateContour(orthogonalizeBuildingPolygon(state.draftBuildingPoints));
  }

  void repairCrossedQuadrilateral() {
    if (state.draftBuildingPoints.length != 4 || !state.hasInvalidBuildingEdges) return;
    final ring = normalizePolygonWinding(state.draftBuildingPoints);
    if (ring.length != 4 || detectPolygonSelfIntersections(ring).isNotEmpty) return;
    _change(
      state.copyWith(
        draftBuildingPoints: ring,
        isBuildingContourClosed: true,
        clearAimCoordinate: true,
        clearError: true,
      ),
    );
  }

  void closeBuildingContour() {
    if (state.draftBuildingPoints.length < 3 || state.isBuildingContourClosed) return;
    _change(
      state.copyWith(
        isBuildingContourClosed: true,
        clearAimCoordinate: true,
        clearActiveOrthoAngle: true,
        clearError: true,
      ),
    );
  }

  void addBuildingVertex(LatLng point) {
    if (state.isBuildingContourClosed || !state.isDrawingAny3DBuilding) return;
    final points = state.draftBuildingPoints;
    if (points.isNotEmpty && haversineDistanceM(points.last, point) < 0.2) return;
    if (state.isDraftRectangle && points.length == 2) {
      final box = buildRotatedRectangleFrom3Points(points.first, points.last, point);
      if (box.depthM < 0.2 || box.widthM < 0.2) {
        state = state.copyWith(errorMessage: 'Отведите третью точку от линии фасада');
        return;
      }
      _change(
        state.copyWith(
          draftBuildingPoints: box.points,
          isBuildingContourClosed: true,
          clearAimCoordinate: true,
          clearActiveOrthoAngle: true,
          clearError: true,
        ),
      );
      return;
    }
    if (points.length >= 3 && haversineDistanceM(points.first, point) < 0.2) {
      closeBuildingContour();
      return;
    }
    if (!_canAppendWall()) return;
    _change(state.copyWith(draftBuildingPoints: [...points, point], clearError: true));
  }

  void setBuildingHeightM(double heightM) {
    final h = heightM.clamp(3.0, state.maxBuildingHeightM);
    if (state.draftBuildingHeightM == h) return;
    _change(state.copyWith(draftBuildingHeightM: h));
  }

  void setHouseFloors(int floors) {
    if (state.tool != NetworkEditorTool.drawHouseBuilding) return;
    final count = floors.clamp(1, 25);
    _change(state.copyWith(draftBuildingHeightM: count * 3.0, draftHouseFloors: count));
  }

  /// Сбрасывает черновик полигона 3D-здания (котельной или дома).
  void clearBuildingDraft() {
    endInteractiveDrag();
    state = state.copyWith(
      clearHistory: true,
      buildingMode: BuildingDrawingMode.rectangle,
      draftBuildingPoints: const [],
      isBuildingContourClosed: false,
      clearEditingBuildingBoilerHouse: true,
      clearEditingBuildingHouse: true,
      clearAimCoordinate: true,
      clearActiveOrthoAngle: true,
      clearError: true,
    );
  }

  void toggleAimMode() {
    final next = state.aimMode == AimInputMode.centerCrosshair
        ? AimInputMode.directTap
        : AimInputMode.centerCrosshair;
    state = state.copyWith(aimMode: next, clearCurrentSnap: true);
  }

  /// Обновляет текущее положение прицела/курсора и активный магнит (`20 pt`).
  /// Возвращает `true`, если магнит только что «схватил» новый объект (для Haptic Feedback).
  bool updateAim(
    LatLng rawPoint,
    SnapTarget? snap, {
    String? actionHint,
    int? orthoAngleDeg,
  }) {
    if (state.isDrawingAny3DBuilding) {
      if (state.isBuildingContourClosed) return false;
      snap = null;
    }
    final prevSnapKey = _snapKey(state.currentSnap);
    final nextSnapKey = _snapKey(snap);
    final snappedCoord = snap?.point ?? rawPoint;

    state = state.copyWith(
      aimCoordinate: snappedCoord,
      currentSnap: snap,
      clearCurrentSnap: snap == null,
      snapActionHint: snap == null ? null : (actionHint ?? snap.label),
      clearSnapActionHint: snap == null,
      activeOrthoAngleDeg: snap != null ? null : orthoAngleDeg,
      clearActiveOrthoAngle: snap != null || orthoAngleDeg == null,
    );
    return nextSnapKey != null && nextSnapKey != prevSnapKey;
  }

  static String? _snapKey(SnapTarget? s) {
    if (s == null) return null;
    if (s.node != null) return 'node:${s.node!.localUuid}';
    if (s.boilerHouse != null) return 'bh:${s.boilerHouse!.id}';
    if (s.location != null) return 'loc:${s.location!.id}';
    if (s.segment != null) return 'seg:${s.segment!.localUuid}';
    return '${s.point.latitude}:${s.point.longitude}';
  }

  /// Ставит начальную точку или промежуточный поворот полилинии.
  void addDrawPoint(LatLng rawPoint, SnapTarget? snap, List<NetworkNodeModel> existingNodes) {
    final pt = snap?.point ?? rawPoint;
    if (state.draftPoints.isEmpty) {
      final existingNode = _existingSnapNode(existingNodes, snap);
      _change(
        state.copyWith(
          tool: NetworkEditorTool.drawSegment,
          startNode: existingNode,
          clearStartNode: existingNode == null,
          startSnap: snap,
          clearStartSnap: snap == null,
          draftPoints: [existingNode?.latLng ?? pt],
          showBrushPicker: false,
          clearError: true,
        ),
      );
      return;
    }

    // Не добавляем дубль в той же точке (< 0.2 м)
    if (haversineDistanceM(state.draftPoints.last, pt) < 0.2) {
      return;
    }
    _change(
      state.copyWith(
        draftPoints: [...state.draftPoints, pt],
        showBrushPicker: false,
        clearError: true,
      ),
    );
  }

  /// Бесшовное продолжение трассы (`+ Продолжить с другой трубой`):
  /// закрепляет `startNode` за конечным узлом предыдущего участка (или выбранной ТК).
  void startContinueFromNode(
    NetworkNodeModel node, {
    PipeSegmentModel? templateSegment,
    bool openBrushPicker = false,
  }) {
    state = state.copyWith(
      isActive: true,
      tool: NetworkEditorTool.drawSegment,
      startNode: node,
      clearStartSnap: true,
      draftPoints: [node.latLng],
      clearEditingSegment: true,
      editingVertices: const [],
      clearHistory: true,
      scissorsCuts: const [],
      lastSavedTemplate: templateSegment ?? state.lastSavedTemplate,
      showBrushPicker: openBrushPicker,
      clearError: true,
    );
  }

  void undoLastStep() => _restore(redo: false);
  void redoLastStep() => _restore(redo: true);

  void _restore({required bool redo}) {
    endInteractiveDrag();
    if (state.isSaving || !(redo ? state.canRedo : state.canUndo)) return;
    if (state.isDrawingAny3DBuilding) {
      final stack = redo ? state.buildingRedoStack : state.buildingUndoStack;
      final snapshot = stack.last;
      final remaining = stack.sublist(0, stack.length - 1);
      state = state.copyWith(
        buildingMode: snapshot.mode,
        draftBuildingPoints: snapshot.points,
        isBuildingContourClosed: snapshot.closed,
        draftBuildingHeightM: snapshot.height,
        draftHouseKind: snapshot.kind,
        draftHouseFloors: snapshot.floors,
        buildingUndoStack: redo
            ? _push(state.buildingUndoStack, state.buildingSnapshot)
            : remaining,
        buildingRedoStack: redo
            ? remaining
            : _push(state.buildingRedoStack, state.buildingSnapshot),
        clearError: true,
      );
      return;
    }
    final stack = redo ? state.vertexRedoStack : state.vertexUndoStack;
    // Начало от ранее сохранённой точки может не иметь собственного снимка.
    final snapshot = stack.isNotEmpty ? stack.last : (points: <LatLng>[], node: null, snap: null);
    final remaining = stack.isEmpty ? stack : stack.sublist(0, stack.length - 1);
    state = state.copyWith(
      draftPoints: state.tool == NetworkEditorTool.drawSegment ? snapshot.points : null,
      editingVertices: state.tool == NetworkEditorTool.editVertices ? snapshot.points : null,
      scissorsCuts: state.tool == NetworkEditorTool.splitScissors ? snapshot.points : null,
      startNode: snapshot.node,
      clearStartNode: snapshot.node == null,
      startSnap: snapshot.snap,
      clearStartSnap: snapshot.snap == null,
      vertexUndoStack: redo ? _push(state.vertexUndoStack, state.vertexSnapshot) : remaining,
      vertexRedoStack: redo ? remaining : _push(state.vertexRedoStack, state.vertexSnapshot),
      clearError: true,
    );
  }

  /// Собирает черновик узлов и сегмента при нажатии «Завершить участок»,
  /// чтобы сразу открыть шторку свойств участка (`PipeSegmentSheet`).
  SegmentDraftResult? buildFinishedSegmentDraft({
    required NetworkNodeType endNodeType,
    String? endNodeName,
    required List<NetworkNodeModel> existingNodes,
    SnapTarget? endSnap,
    LatLng? fallbackEndPoint,
  }) {
    final pts = List<LatLng>.from(state.draftPoints);
    final resolvedEndPt = endSnap?.point ?? fallbackEndPoint;

    if (pts.isEmpty) {
      state = state.copyWith(errorMessage: 'Сначала поставьте начальную точку трассы');
      return null;
    }

    // Если пользователь вёл прицелом и нажал «Завершить» прямо на конечной точке — добавляем её
    if (resolvedEndPt != null && haversineDistanceM(pts.last, resolvedEndPt) >= 0.3) {
      pts.add(resolvedEndPt);
    }

    if (pts.length < 2 || calculatePolylineLengthM(pts) < 0.3) {
      state = state.copyWith(
        errorMessage: 'Участок слишком короткий — поставьте хотя бы 2 разные точки',
      );
      return null;
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final newlyCreatedNodes = <NetworkNodeModel>[];

    // 1. Определяем или создаём начальный узел (при старте с середины трубы — отложенная врезка tee!)
    NetworkNodeModel startNode;
    PendingEdgeCut? pendingStartEdgeCut;
    if (state.startNode != null) {
      startNode = state.startNode!;
    } else if (state.startSnap?.kind == SnapTargetKind.segmentEdge &&
        state.startSnap?.segment != null) {
      final edgeSeg = state.startSnap!.segment!;
      pendingStartEdgeCut = PendingEdgeCut(
        segment: edgeSeg,
        cutPoint: state.startSnap!.point,
      );
      final teeCount =
          existingNodes.where((n) => !n.isDeleted && n.nodeType == NetworkNodeType.tee).length;
      startNode = NetworkNodeModel(
        localUuid: _uuid.v4(),
        nodeType: NetworkNodeType.tee,
        name: '${NetworkNodeType.tee.shortTitle}-${teeCount + 1}',
        boilerHouseId: edgeSeg.boilerHouseId,
        latitude: state.startSnap!.point.latitude,
        longitude: state.startSnap!.point.longitude,
        syncStatus: 'pending',
        createdAt: nowIso,
        updatedAt: nowIso,
      );
      // Намеренно НЕ добавляем в newlyCreatedNodes: реальный tee-узел создастся при split в saveSegmentAndNodes
    } else {
      startNode = _buildNodeFromSnapOrPoint(
        point: pts.first,
        snap: state.startSnap,
        defaultType: NetworkNodeType.junction,
        existingNodes: existingNodes,
        nowIso: nowIso,
      );
      newlyCreatedNodes.add(startNode);
    }

    // 2. Определяем или создаём конечный узел
    final existingEnd = _existingSnapNode(existingNodes, endSnap);

    late final NetworkNodeModel endNode;
    if (existingEnd != null) {
      endNode = existingEnd;
    } else {
      endNode = _buildNodeFromSnapOrPoint(
        point: pts.last,
        snap: endSnap,
        defaultType: endNodeType,
        customName: endNodeName,
        fallbackBoilerHouseId: startNode.boilerHouseId,
        existingNodes: [...existingNodes, ...newlyCreatedNodes],
        nowIso: nowIso,
      );
      newlyCreatedNodes.add(endNode);
    }

    if (startNode.localUuid == endNode.localUuid) {
      state = state.copyWith(errorMessage: 'Начальный и конечный узлы не могут совпадать');
      return null;
    }

    pts[0] = startNode.latLng;
    pts[pts.length - 1] = endNode.latLng;

    final bhId = startNode.boilerHouseId ?? endNode.boilerHouseId;
    final defaultRole = endNode.nodeType == NetworkNodeType.buildingEntry
        ? NetworkRole.branch
        : (startNode.nodeType == NetworkNodeType.boilerHouse
            ? NetworkRole.trunk
            : NetworkRole.distribution);

    final brush = state.activeBrush;
    final seg = PipeSegmentModel(
      localUuid: _uuid.v4(),
      boilerHouseId: bhId,
      startNodeId: startNode.backendId,
      endNodeId: endNode.backendId,
      startNodeLocalUuid: startNode.localUuid,
      endNodeLocalUuid: endNode.localUuid,
      name: '${startNode.displayName} → ${endNode.displayName}',
      coordinates: pts,
      calculatedLengthM: calculatePolylineLengthM(pts),
      networkRole: defaultRole,
      pipeCount: brush.pipeCount,
      dnSupplyMm: brush.dnSupplyMm,
      dnReturnMm: brush.dnSupplyMm,
      material: brush.material,
      insulationType: brush.insulationType,
      layingMethod: brush.layingMethod,
      isDraft: false,
      syncStatus: 'pending',
      createdAt: nowIso,
      updatedAt: nowIso,
    );

    return SegmentDraftResult(
      startNode: startNode,
      endNode: endNode,
      segment: seg,
      newlyCreatedNodes: newlyCreatedNodes,
      pendingStartEdgeCut: pendingStartEdgeCut,
    );
  }

  /// Сохраняет новый или обновлённый участок + созданные узлы (Optimistic UI в Drift + SyncWorker).
  /// Если передан `pendingStartEdgeCut`, материализует врезку тройника в старый сегмент только сейчас
  /// (при реальном сохранении, а не в момент начала рисования).
  Future<PipeSegmentModel> saveSegmentAndNodes({
    required PipeSegmentModel segment,
    List<NetworkNodeModel> upsertNodes = const [],
    bool clearDrawing = true,
    PendingEdgeCut? pendingStartEdgeCut,
  }) async {
    final session = _session;
    state = state.copyWith(isSaving: true, clearError: true);
    try {
      var effectiveSegment = segment;
      if (pendingStartEdgeCut != null) {
        final splitRes = await _splitSegmentForTee(
          pendingStartEdgeCut.segment,
          pendingStartEdgeCut.cutPoint,
        );
        if (session != _session) throw StateError('Сессия редактора завершена');
        if (splitRes == null) {
          throw StateError('Не удалось выполнить врезку тройника в исходный участок');
        }
        final tee = splitRes.teeNode;
        final updatedCoords = List<LatLng>.from(effectiveSegment.coordinates);
        if (updatedCoords.isNotEmpty) {
          updatedCoords[0] = tee.latLng;
        }
        effectiveSegment = effectiveSegment.copyWith(
          startNodeId: tee.backendId,
          startNodeLocalUuid: tee.localUuid,
          boilerHouseId: effectiveSegment.boilerHouseId ?? tee.boilerHouseId,
          coordinates: updatedCoords,
        );
      }

      final repo = ref.read(syncRepositoryProvider);
      final recomputedDraft = effectiveSegment.dnSupplyMm == null ||
          effectiveSegment.material == null ||
          effectiveSegment.insulationType == null;
      final normalized = effectiveSegment.copyWith(
        calculatedLengthM: calculatePolylineLengthM(effectiveSegment.coordinates),
        isDraft: recomputedDraft,
        syncStatus: 'pending',
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );

      final localVersion = await repo.saveLocalNetworkMutation(
        upsertNodes: upsertNodes,
        upsertSegments: [normalized],
        expectedSegment: segment.backendId == null ? null : segment,
      );
      if (session != _session) return normalized.copyWith(updatedAt: localVersion);

      state = state.copyWith(
        isSaving: false,
        lastSavedTemplate: normalized.copyWith(updatedAt: localVersion),
        activeBrush: PipeBrushPreset.fromSegment(normalized),
        clearHistory: clearDrawing,
        draftPoints: clearDrawing ? const [] : state.draftPoints,
        clearStartNode: clearDrawing,
        clearStartSnap: clearDrawing,
        showBrushPicker: clearDrawing ? false : state.showBrushPicker,
      );

      _triggerBackgroundSync();
      return normalized.copyWith(updatedAt: localVersion);
    } catch (e) {
      if (session == _session) state = state.copyWith(isSaving: false, errorMessage: e.toString());
      rethrow;
    }
  }

  /// Кнопка «Стык (сменить трубу)»: фиксирует текущий участок в последней точке,
  /// создаёт узел-стык (`junction` / `heatChamber`), сохраняет участок с текущей кистью
  /// и мгновенно продолжает рисование следующего участка от этого стыка, открывая выбор трубы.
  Future<({PipeSegmentModel savedSegment, NetworkNodeModel junctionNode})?>
      commitJunctionAndContinue({
    required List<NetworkNodeModel> existingNodes,
    NetworkNodeType junctionType = NetworkNodeType.junction,
    LatLng? fallbackEndPoint,
  }) async {
    final session = _session;
    final draft = buildFinishedSegmentDraft(
      endNodeType: junctionType,
      existingNodes: existingNodes,
      fallbackEndPoint: fallbackEndPoint,
    );
    if (draft == null) return null;

    final saved = await saveSegmentAndNodes(
      segment: draft.segment,
      upsertNodes: draft.newlyCreatedNodes,
      clearDrawing: true,
      pendingStartEdgeCut: draft.pendingStartEdgeCut,
    );
    if (session != _session) return null;

    // Сразу продолжаем трассу от нового стыка и открываем быстрый выбор следующей трубы
    state = state.copyWith(
      isActive: true,
      tool: NetworkEditorTool.drawSegment,
      startNode: draft.endNode,
      clearStartSnap: true,
      draftPoints: [draft.endNode.latLng],
      showBrushPicker: true,
      clearError: true,
    );
    return (savedSegment: saved, junctionNode: draft.endNode);
  }

  /// Начинает новую ветку от середины существующего участка БЕЗ мгновенного разреза в БД/на сервере.
  /// Реальный тройник (`tee`) и разрез исходного сегмента выполнятся только при сохранении ветки;
  /// при нажатии `Esc` / `Сброс` / `Undo` старая труба остаётся полностью нетронутой.
  bool startBranchFromSegmentEdge({
    required PipeSegmentModel targetSegment,
    required LatLng cutPoint,
  }) {
    final edgeSnap = SnapTarget(
      kind: SnapTargetKind.segmentEdge,
      point: cutPoint,
      distancePx: 0,
      label: targetSegment.shortMapLabel,
      segment: targetSegment,
    );
    state = state.copyWith(
      isActive: true,
      tool: NetworkEditorTool.drawSegment,
      clearStartNode: true,
      clearHistory: true,
      startSnap: edgeSnap,
      draftPoints: [cutPoint],
      clearError: true,
    );
    return true;
  }

  /// Завершение/замыкание рисуемого участка кликом по захваченному магнитом объекту:
  /// - на узел / котельную / дом → стыковка или замыкание кольца;
  /// - на середину существующего участка → автоматический разрез с врезкой `tee` + стыковка!
  Future<({PipeSegmentModel savedSegment, NetworkNodeModel endNode, bool closedRing, bool insertedTee})?>
      completeSegmentToSnap({
    required SnapTarget endSnap,
    required List<NetworkNodeModel> existingNodes,
    required List<PipeSegmentModel> existingSegments,
  }) async {
    final session = _session;
    if (state.draftPoints.isEmpty) return null;
    if (state.draftPoints.length < 2 &&
        haversineDistanceM(state.draftPoints.first, endSnap.point) < 0.3) {
      state = state.copyWith(
        errorMessage: 'Участок слишком короткий — поставьте точку дальше от начала',
      );
      return null;
    }

    final origStartEdgeSeg =
        (state.startNode == null && state.startSnap?.kind == SnapTargetKind.segmentEdge)
            ? state.startSnap!.segment
            : null;
    final origStartEdgePoint = origStartEdgeSeg != null ? state.startSnap!.point : null;

    var workingNodes = List<NetworkNodeModel>.from(existingNodes);
    List<PipeSegmentModel> startSplitCreated = const [];

    // 0. Если старт был отложенной врезкой в середину сегмента — материализуем его только сейчас
    if (origStartEdgeSeg != null && origStartEdgePoint != null) {
      state = state.copyWith(isSaving: true, clearError: true);
      final startSplit = await _splitSegmentForTee(origStartEdgeSeg, origStartEdgePoint);
      if (session != _session) return null;
      if (startSplit == null) {
        state = state.copyWith(isSaving: false, errorMessage: 'Не удалось врезать стартовый тройник');
        return null;
      }
      startSplitCreated = startSplit.createdSegments;
      workingNodes.add(startSplit.teeNode);
      final updatedDraftPts = List<LatLng>.from(state.draftPoints);
      updatedDraftPts[0] = startSplit.teeNode.latLng;
      state = state.copyWith(
        startNode: startSplit.teeNode,
        clearStartSnap: true,
        draftPoints: updatedDraftPts,
      );
    }

    // 1. Врезка тройника в середину существующего сегмента на конечной точке (без разрыва графа!)
    if (endSnap.kind == SnapTargetKind.segmentEdge && endSnap.segment != null) {
      state = state.copyWith(isSaving: true, clearError: true);
      try {
        // Если оба конца врезаны в один и тот же исходный сегмент — режем соответствующую новую половину
        PipeSegmentModel targetEndSeg = endSnap.segment!;
        if (origStartEdgeSeg != null &&
            targetEndSeg.localUuid == origStartEdgeSeg.localUuid &&
            startSplitCreated.isNotEmpty) {
          targetEndSeg = _pickClosestSegmentPiece(startSplitCreated, endSnap.point);
        }

        final splitRes = await _splitSegmentForTee(targetEndSeg, endSnap.point);
        if (session != _session) return null;
        if (splitRes == null) {
          state = state.copyWith(isSaving: false);
          return null;
        }
        final teeNode = splitRes.teeNode;
        final teeSnap = SnapTarget(
          kind: SnapTargetKind.node,
          point: teeNode.latLng,
          distancePx: 0,
          label: teeNode.displayName,
          node: teeNode,
        );
        workingNodes = [...workingNodes, teeNode];
        final draft = buildFinishedSegmentDraft(
          endNodeType: NetworkNodeType.tee,
          existingNodes: workingNodes,
          endSnap: teeSnap,
        );
        if (draft == null) {
          state = state.copyWith(isSaving: false);
          return null;
        }
        final startCompUuid = origStartEdgeSeg?.startNodeLocalUuid ?? draft.startNode.localUuid;
        final closedRing = areNodesInSameComponent(
          startCompUuid,
          endSnap.segment!.startNodeLocalUuid,
          existingSegments,
        );
        final saved = await saveSegmentAndNodes(
          segment: draft.segment,
          upsertNodes: draft.newlyCreatedNodes,
          clearDrawing: true,
        );
        if (session != _session) return null;
        return (
          savedSegment: saved,
          endNode: teeNode,
          closedRing: closedRing,
          insertedTee: true,
        );
      } catch (e) {
        if (session == _session) state = state.copyWith(isSaving: false, errorMessage: e.toString());
        return null;
      }
    }

    // 2. Стыковка к узлу / котельной / дому (включая замыкание кольца!)
    final endType = switch (endSnap.kind) {
      SnapTargetKind.boilerHouse => NetworkNodeType.boilerHouse,
      SnapTargetKind.location => NetworkNodeType.buildingEntry,
      SnapTargetKind.node => endSnap.node?.nodeType ?? NetworkNodeType.junction,
      SnapTargetKind.segmentEdge => NetworkNodeType.tee,
    };

    final draft = buildFinishedSegmentDraft(
      endNodeType: endType,
      existingNodes: workingNodes,
      endSnap: endSnap,
    );
    if (draft == null) return null;

    final startCompUuid = origStartEdgeSeg?.startNodeLocalUuid ?? draft.startNode.localUuid;
    final closedRing = areNodesInSameComponent(
      startCompUuid,
      draft.endNode.localUuid,
      existingSegments,
    );

    final saved = await saveSegmentAndNodes(
      segment: draft.segment,
      upsertNodes: draft.newlyCreatedNodes,
      clearDrawing: true,
    );
    if (session != _session) return null;
    return (
      savedSegment: saved,
      endNode: draft.endNode,
      closedRing: closedRing,
      insertedTee: origStartEdgeSeg != null,
    );
  }

  PipeSegmentModel _pickClosestSegmentPiece(List<PipeSegmentModel> pieces, LatLng pt) {
    PipeSegmentModel best = pieces.first;
    double bestDist = double.infinity;
    for (final p in pieces) {
      if (p.coordinates.length < 2) continue;
      for (int i = 0; i < p.coordinates.length - 1; i++) {
        final a = p.coordinates[i];
        final b = p.coordinates[i + 1];
        final mid = LatLng((a.latitude + b.latitude) / 2, (a.longitude + b.longitude) / 2);
        final d = math.min(
          haversineDistanceM(pt, mid),
          math.min(haversineDistanceM(pt, a), haversineDistanceM(pt, b)),
        );
        if (d < bestDist) {
          bestDist = d;
          best = p;
        }
      }
    }
    return best;
  }

  /// Внутренний помощник: делит существующий сегмент на 2 в точке `cutPoint` с узлом `tee`.
  Future<({NetworkNodeModel teeNode, List<PipeSegmentModel> createdSegments})?>
      _splitSegmentForTee(
    PipeSegmentModel targetSegment,
    LatLng cutPoint,
  ) async {
    final session = _session;
    targetSegment = await _currentGeometry(targetSegment);
    if (session != _session) return null;
    final isOffline = _isOfflineSafe();
    if (!isOffline && !targetSegment.isPendingSync &&
        targetSegment.backendId != null && targetSegment.backendId! > 0) {
      try {
        final res = await ref.read(heatingNetworkServiceProvider).splitSegment(
          segmentId: targetSegment.backendId!,
          ifUnmodifiedSince: targetSegment.updatedAt ?? targetSegment.createdAt,
          cuts: [
            {
              'latitude': cutPoint.latitude,
              'longitude': cutPoint.longitude,
              'node_type': NetworkNodeType.tee.wire,
            },
          ],
        );
        if (session != _session) return null;
        if (res.createdNodes.isNotEmpty) {
          return (
            teeNode: res.createdNodes.first,
            createdSegments: res.createdSegments,
          );
        }
        return null;
      } catch (_) {
        // При потере ответа разрез уже мог быть выполнен на сервере.
        // Не создаём повторную локальную операцию и при конфликте версий.
        return null;
      }
    }
    final repo = ref.read(syncRepositoryProvider);
    final res = await repo.splitSegmentOffline(
      segment: targetSegment,
      cutPoints: [cutPoint],
      cutNodeTypes: const [NetworkNodeType.tee],
    );
    if (session != _session) return null;
    _triggerBackgroundSync();
    if (res.createdNodes.isEmpty) return null;
    return (
      teeNode: res.createdNodes.first,
      createdSegments: res.createdSegments,
    );
  }

  /// Сохраняет карточку узла / ТК (вкл. задвижки и оснащение).
  Future<NetworkNodeModel> saveNode(NetworkNodeModel node) async {
    final session = _session;
    state = state.copyWith(isSaving: true, clearError: true);
    try {
      final repo = ref.read(syncRepositoryProvider);
      final normalized = node.copyWith(
        syncStatus: 'pending',
        updatedAt: DateTime.now().toUtc().toIso8601String(),
      );
      final localVersion = await repo.saveLocalNetworkMutation(
        upsertNodes: [normalized],
        expectedNode: node.backendId == null ? null : node,
      );
      if (session != _session) return normalized.copyWith(updatedAt: localVersion);
      state = state.copyWith(isSaving: false);
      _triggerBackgroundSync();
      return normalized.copyWith(updatedAt: localVersion);
    } catch (e) {
      if (session == _session) state = state.copyWith(isSaving: false, errorMessage: e.toString());
      rethrow;
    }
  }

  /// Удаление участка (soft-delete локально + batch-sync).
  Future<void> deleteSegment(PipeSegmentModel segment) async {
    final session = _session;
    final repo = ref.read(syncRepositoryProvider);
    await repo.saveLocalNetworkMutation(
      deleteSegmentUuids: [segment.localUuid],
      expectedSegment: segment.backendId == null ? null : segment,
    );
    if (session == _session) _triggerBackgroundSync();
  }

  /// Удаление узла (если нет подключённых активных участков).
  Future<void> deleteNode(NetworkNodeModel node, List<PipeSegmentModel> activeSegments) async {
    final session = _session;
    final attached = activeSegments.where(
      (s) =>
          !s.isDeleted &&
          (s.startNodeLocalUuid == node.localUuid ||
              s.endNodeLocalUuid == node.localUuid ||
              (node.backendId != null &&
                  (s.startNodeId == node.backendId || s.endNodeId == node.backendId))),
    );
    if (attached.isNotEmpty) {
      throw StateError('Сначала удалите подключённые к узлу участки (${attached.length} шт.)');
    }
    final repo = ref.read(syncRepositoryProvider);
    await repo.saveLocalNetworkMutation(
      deleteNodeUuids: [node.localUuid],
      expectedNode: node.backendId == null ? null : node,
    );
    if (session == _session) _triggerBackgroundSync();
  }

  /// Быстрая установка отдельной тепловой камеры (инструмент «Добавить ТК»).
  Future<NetworkNodeModel> placeStandaloneChamber({
    required LatLng point,
    required List<NetworkNodeModel> existingNodes,
    int? boilerHouseId,
    String? customName,
  }) async {
    final tkCount = existingNodes
        .where((n) => !n.isDeleted && n.nodeType == NetworkNodeType.heatChamber)
        .length;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final node = NetworkNodeModel(
      localUuid: _uuid.v4(),
      nodeType: NetworkNodeType.heatChamber,
      name: (customName != null && customName.trim().isNotEmpty)
          ? customName.trim()
          : 'ТК-${tkCount + 1}',
      boilerHouseId: boilerHouseId,
      latitude: point.latitude,
      longitude: point.longitude,
      syncStatus: 'pending',
      createdAt: nowIso,
      updatedAt: nowIso,
    );
    return saveNode(node);
  }

  // ---------------------------------------------------------------------------
  // Правка промежуточных вершин полилинии (editVertices)
  // ---------------------------------------------------------------------------

  void startEditVertices(PipeSegmentModel seg) {
    endInteractiveDrag();
    state = state.copyWith(
      isActive: true,
      clearStartNode: true,
      clearStartSnap: true,
      tool: NetworkEditorTool.editVertices,
      editingSegment: seg,
      editingVertices: List<LatLng>.from(seg.coordinates),
      clearHistory: true,
      draftPoints: const [],
      scissorsCuts: const [],
      clearError: true,
    );
  }

  /// В черновике фиксирована только начальная точка, у сохранённого
  /// участка оба конца принадлежат узлам сети.
  void moveIntermediateVertex(int index, LatLng newPos) {
    final draft = state.tool == NetworkEditorTool.drawSegment;
    if (!draft && state.tool != NetworkEditorTool.editVertices) return;
    final points = draft ? state.draftPoints : state.editingVertices;
    if (index <= 0 || index >= points.length - (draft ? 0 : 1)) return;
    if (points[index] == newPos) return;
    final next = List.of(points)..[index] = newPos;
    _change(
      state.copyWith(
        draftPoints: draft ? next : null,
        editingVertices: draft ? null : next,
        clearError: true,
      ),
    );
  }

  void insertIntermediateVertex(int afterIndex, LatLng pos) {
    if (afterIndex < 0 || afterIndex >= state.editingVertices.length - 1) return;
    final next = List.of(state.editingVertices)..insert(afterIndex + 1, pos);
    _change(state.copyWith(editingVertices: next, clearError: true));
  }

  void removeIntermediateVertex(int index) {
    final draft = state.tool == NetworkEditorTool.drawSegment;
    if (!draft && state.tool != NetworkEditorTool.editVertices) return;
    final points = draft ? state.draftPoints : state.editingVertices;
    if (index <= 0 || index >= points.length - (draft ? 0 : 1)) return;
    final next = List.of(points)..removeAt(index);
    _change(
      state.copyWith(
        draftPoints: draft ? next : null,
        editingVertices: draft ? null : next,
        clearError: true,
      ),
    );
  }

  Future<PipeSegmentModel?> commitEditedVertices() async {
    final session = _session;
    final original = state.editingSegment;
    if (original == null || state.isSaving || state.editingVertices.length < 2) return null;
    state = state.copyWith(isSaving: true, clearError: true);
    try {
      final seg = await _currentGeometry(original);
      if (session != _session) return null;
      if (!identical(state.editingSegment, original)) {
        state = state.copyWith(isSaving: false);
        return null;
      }
      final updated = seg.copyWith(
        coordinates: state.editingVertices,
        calculatedLengthM: calculatePolylineLengthM(state.editingVertices),
      );
      final saved = await saveSegmentAndNodes(segment: updated, clearDrawing: false);
      if (session != _session) return null;
      state = state.copyWith(
        tool: NetworkEditorTool.idle,
        clearEditingSegment: true,
        editingVertices: const [],
        clearHistory: true,
      );
      return saved;
    } catch (e) {
      if (session == _session) state = state.copyWith(isSaving: false, errorMessage: _editError(e));
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Инструмент «Ножницы» (Split на 2 или 3 независимых сегмента)
  // ---------------------------------------------------------------------------

  void startScissors(PipeSegmentModel seg) {
    endInteractiveDrag();
    state = state.copyWith(
      isActive: true,
      clearStartNode: true,
      clearStartSnap: true,
      clearHistory: true,
      tool: NetworkEditorTool.splitScissors,
      editingSegment: seg,
      scissorsCuts: const [],
      draftPoints: const [],
      editingVertices: const [],
      clearError: true,
    );
  }

  /// Добавляет точку разреза (1-ю или 2-ю), автоматически проецируя её на ось трубы.
  bool addScissorsCutPoint(LatLng rawPoint) {
    final seg = state.editingSegment;
    if (seg == null) return false;
    if (state.scissorsCuts.length >= 2) {
      state = state.copyWith(errorMessage: 'Можно указать 1 или 2 точки разреза');
      return false;
    }
    try {
      final proj = projectPointOntoPolyline(rawPoint, seg.coordinates);
      final candidateCuts = [...state.scissorsCuts, proj.point];
      // Сразу валидируем через splitPolylineAtPoints, чтобы отсечь разрезы < 0.5 м
      splitPolylineAtPoints(seg.coordinates, candidateCuts);
      _change(state.copyWith(scissorsCuts: candidateCuts, clearError: true));
      return true;
    } catch (e) {
      state = state.copyWith(errorMessage: e.toString().replaceFirst('Invalid argument(s): ', ''));
      return false;
    }
  }

  /// Выполняет разрез участка (онлайн через `/split` или офлайн через `splitSegmentOffline`).
  /// Возвращает созданные сегменты (при 2 точках разреза `[1]` — средний ремонтный кусок!).
  Future<({List<NetworkNodeModel> createdNodes, List<PipeSegmentModel> createdSegments})?>
      executeScissorsSplit({
    NetworkNodeType cutNodeType = NetworkNodeType.junction,
  }) async {
    final session = _session;
    final original = state.editingSegment;
    if (original == null || state.isSaving || state.scissorsCuts.isEmpty) return null;

    state = state.copyWith(isSaving: true, clearError: true);
    try {
      final seg = await _currentGeometry(original);
      if (session != _session) return null;
      if (!identical(state.editingSegment, original)) {
        state = state.copyWith(isSaving: false);
        return null;
      }
      final isOffline = _isOfflineSafe();
      late ({List<NetworkNodeModel> createdNodes, List<PipeSegmentModel> createdSegments}) res;

      if (!isOffline && seg.backendId != null && seg.backendId! > 0 && !seg.isPendingSync) {
        final service = ref.read(heatingNetworkServiceProvider);
        res = await service.splitSegment(
          segmentId: seg.backendId!,
          ifUnmodifiedSince: seg.updatedAt ?? seg.createdAt,
          cuts: state.scissorsCuts
              .map(
                (pt) => {
                  'latitude': pt.latitude,
                  'longitude': pt.longitude,
                  'node_type': cutNodeType.wire,
                  'local_uuid': _uuid.v4(),
                },
              )
              .toList(),
        );
      } else {
        final repo = ref.read(syncRepositoryProvider);
        res = await repo.splitSegmentOffline(
          segment: seg,
          cutPoints: state.scissorsCuts,
          cutNodeTypes: List.filled(state.scissorsCuts.length, cutNodeType),
        );
        if (session == _session) _triggerBackgroundSync();
      }
      if (session != _session) return null;

      state = state.copyWith(
        isSaving: false,
        tool: NetworkEditorTool.idle,
        clearEditingSegment: true,
        clearHistory: true,
        scissorsCuts: const [],
      );
      return res;
    } catch (e) {
      if (session == _session) state = state.copyWith(isSaving: false, errorMessage: e.toString());
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  bool _isOfflineSafe() {
    try {
      return ref.read(isOfflineProvider);
    } catch (_) {
      return false;
    }
  }

  void _triggerBackgroundSync() {
    try {
      if (!_isOfflineSafe()) {
        ref.read(syncWorkerProvider).syncPending();
      }
    } catch (_) {}
  }

  /// У длинного здания может быть несколько вводов. Переиспользуем только
  /// узел того же здания у выбранной точки стены. Без контура сохраняем
  /// старую привязку по идентификатору.
  NetworkNodeModel? _existingSnapNode(List<NetworkNodeModel> nodes, SnapTarget? snap) {
    if (snap == null || snap.node != null) return snap?.node;
    final bhId = snap.boilerHouse?.id;
    final locId = snap.location?.id;
    if (bhId == null && locId == null) return null;
    NetworkNodeModel? best;
    var distance = snap.isWallEntry ? 0.5 : double.infinity;
    for (final n in nodes) {
      if (n.isDeleted) continue;
      final matches = bhId != null
          ? n.nodeType == NetworkNodeType.boilerHouse && n.boilerHouseId == bhId
          : n.nodeType == NetworkNodeType.buildingEntry && n.locationId == locId;
      if (!matches) continue;
      final d = haversineDistanceM(n.latLng, snap.point);
      if (d <= distance) {
        best = n;
        distance = d;
      }
    }
    return best;
  }

  NetworkNodeModel _buildNodeFromSnapOrPoint({
    required LatLng point,
    required SnapTarget? snap,
    required NetworkNodeType defaultType,
    String? customName,
    int? fallbackBoilerHouseId,
    required List<NetworkNodeModel> existingNodes,
    required String nowIso,
  }) {
    if (snap?.boilerHouse != null) {
      final bh = snap!.boilerHouse!;
      return NetworkNodeModel(
        localUuid: _uuid.v4(),
        nodeType: NetworkNodeType.boilerHouse,
        name: bh.address,
        boilerHouseId: bh.id,
        latitude: snap.point.latitude,
        longitude: snap.point.longitude,
        syncStatus: 'pending',
        createdAt: nowIso,
        updatedAt: nowIso,
      );
    }
    if (snap?.location != null) {
      final loc = snap!.location!;
      return NetworkNodeModel(
        localUuid: _uuid.v4(),
        nodeType: NetworkNodeType.buildingEntry,
        name: 'Ввод ${loc.name}',
        boilerHouseId: (loc.boilerHouseId ?? 0) > 0 ? loc.boilerHouseId : fallbackBoilerHouseId,
        locationId: loc.id,
        latitude: snap.point.latitude,
        longitude: snap.point.longitude,
        syncStatus: 'pending',
        createdAt: nowIso,
        updatedAt: nowIso,
      );
    }

    final sameTypeCount =
        existingNodes.where((n) => !n.isDeleted && n.nodeType == defaultType).length;
    final defaultName = (customName != null && customName.trim().isNotEmpty)
        ? customName.trim()
        : '${defaultType.shortTitle}-${sameTypeCount + 1}';

    return NetworkNodeModel(
      localUuid: _uuid.v4(),
      nodeType: defaultType,
      name: defaultName,
      boilerHouseId: fallbackBoilerHouseId,
      latitude: point.latitude,
      longitude: point.longitude,
      syncStatus: 'pending',
      createdAt: nowIso,
      updatedAt: nowIso,
    );
  }
}

final networkEditorProvider =
    NotifierProvider<NetworkEditorController, NetworkEditorState>(
  NetworkEditorController.new,
);
