/// Интерактивный 3D-разрез и технологическая схема котельной («Живая котельная»)
/// в стиле **iOS 27.2.1 Liquid Glass**:
/// - Режим 3D (`auto_25d` по умолчанию): фотореалистичный изометрический 3D-разрез
///   котельной под реальное число котлов (`1`, `2`, `3`, `4+` котла) в точном формате `16:9`
///   с живым слоем анимации (поток по цветным трубам, пульсирующая красная подсветка
///   аварийных котлов, тёплое свечение работающих горелок, кликабельные трубы и пины
///   `Г`, `1..N`, `Н`, `Н`, `П`, `Э`);
/// - Переключатель `3D | Схема` прямо в шапке полотна позволяет мгновенно переключиться
///   на минималистичную векторную мнемосхему;
/// - Режим `custom_image`: пользовательский 3D-рендер по URL с `InteractiveViewer`
///   и наложением тех же живых пинов в координатах `0..1`;
/// - Клик по пину или прямо по трубе открывает стеклянный поповер `IosMapLiquidGlass`;
/// - На активную аварию выводится матовый стеклянный алерт-баннер с рекомендацией
///   и кнопкой «Создать инцидент» — строго в пределах полотна (без обрезания).
library;

import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../models/telemetry_models.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';
import 'boiler_3d_scene_layouts.dart';
import 'twin_node_popover.dart';

class BoilerDigitalTwinCanvas extends StatefulWidget {
  final BoilerTelemetryLatestModel latest;
  final BoilerTelemetryConfigModel config;
  final List<BoilerTelemetryEventModel> activeEvents;
  final void Function(UnitTelemetryModel unit)? onOpenUnitPassport;
  final void Function(String? nodeKey, String title)? onShowTrend;
  final void Function(BoilerTelemetryEventModel event)? onCreateOrOpenIncident;

  const BoilerDigitalTwinCanvas({
    super.key,
    required this.latest,
    required this.config,
    this.activeEvents = const [],
    this.onOpenUnitPassport,
    this.onShowTrend,
    this.onCreateOrOpenIncident,
  });

  @override
  State<BoilerDigitalTwinCanvas> createState() => _BoilerDigitalTwinCanvasState();
}

class _BoilerDigitalTwinCanvasState extends State<BoilerDigitalTwinCanvas>
    with TickerProviderStateMixin {
  late final AnimationController _flowCtrl;
  late final AnimationController _pulseCtrl;

  String? _selectedNodeKey;
  TwinPipeKind? _selectedPipe;
  String? _hoveredNodeKey;
  TwinPipeKind? _hoveredPipe;

  /// Локальное переключение между фотореалистичным 3D-разрезом и 2D-схемой.
  bool _schematicMode = false;
  int _boilerGroup = 0;

  /// Позволяет временно свернуть наложенный алерт-баннер, чтобы рассмотреть зал целиком.
  bool _alertCollapsed = false;

  @override
  void initState() {
    super.initState();
    _flowCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    )..repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant BoilerDigitalTwinCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    final boilers = widget.latest.boilers;
    if (oldWidget.latest.boilerHouseId != widget.latest.boilerHouseId) {
      _boilerGroup = 0;
      _selectedNodeKey = _hoveredNodeKey = null;
      _selectedPipe = _hoveredPipe = null;
    } else {
      final selected = boilers.indexWhere((b) => b.nodeKey == _selectedNodeKey);
      if (selected >= 0) _boilerGroup = selected ~/ 4;
      if (_boilerGroup * 4 >= boilers.length) _boilerGroup = 0;
      if (_selectedUnit == null) _selectedNodeKey = null;
    }
    final oldEventId = _findPrimaryEvent(oldWidget.activeEvents)?.id;
    final newEventId = _primaryCriticalEvent?.id;
    if (oldEventId != newEventId && newEventId != null) {
      _alertCollapsed = false;
    }
  }

  @override
  void dispose() {
    _flowCtrl.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  UnitTelemetryModel? get _selectedUnit {
    if (_selectedNodeKey == null) return null;
    for (final u in widget.latest.units) {
      if (u.nodeKey == _selectedNodeKey) return u;
    }
    return null;
  }

  BoilerTelemetryEventModel? _findPrimaryEvent(List<BoilerTelemetryEventModel> events) {
    for (final e in events) {
      if (e.severity == 'critical') return e;
    }
    return events.isNotEmpty ? events.first : null;
  }

  BoilerTelemetryEventModel? get _primaryCriticalEvent =>
      _findPrimaryEvent(widget.activeEvents);

  void _selectNode(String nodeKey) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedPipe = null;
      _selectedNodeKey = (_selectedNodeKey == nodeKey) ? null : nodeKey;
    });
  }

  void _selectPipe(TwinPipeKind pipe) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedNodeKey = null;
      _selectedPipe = (_selectedPipe == pipe) ? null : pipe;
    });
  }

  void _clearSelection() {
    if (_selectedNodeKey != null || _selectedPipe != null) {
      setState(() {
        _selectedNodeKey = null;
        _selectedPipe = null;
      });
    }
  }

  Map<String, Offset> _extractCustomPins() {
    final customPins = <String, Offset>{};
    final layout = widget.config.twinLayoutJson;
    if (widget.config.twinVisualMode == 'custom_image' && layout != null) {
      final list = layout['pins'] as List<dynamic>? ?? const [];
      for (final raw in list) {
        if (raw is Map) {
          final nk = raw['node_key']?.toString();
          final x = (raw['x'] as num?)?.toDouble();
          final y = (raw['y'] as num?)?.toDouble();
          if (nk != null && x != null && y != null) {
            customPins[nk] = Offset(x.clamp(0.05, 0.95), y.clamp(0.08, 0.92));
          }
        }
      }
    }
    return customPins;
  }

  /// Координаты пинов для векторной 2D-схемы (или при fallback).
  Map<String, Offset> _computeSchematicPins(
    List<UnitTelemetryModel> units,
    Map<String, Offset> customPins,
  ) {
    final result = <String, Offset>{};
    final boilers = units.where((u) => u.kind == 'boiler').toList()
      ..sort((a, b) => (a.boilerNumber ?? 0).compareTo(b.boilerNumber ?? 0));
    final netPumps = units.where((u) => u.kind == 'network_pump').toList();

    final bCount = math.max(1, boilers.length);
    const double startX = 0.25;
    const double endX = 0.67;
    for (int i = 0; i < boilers.length; i++) {
      final nk = boilers[i].nodeKey;
      if (customPins.containsKey(nk)) {
        result[nk] = customPins[nk]!;
      } else {
        final t = bCount == 1 ? 0.5 : i / (bCount - 1);
        final x = startX + (endX - startX) * t;
        final y = 0.48 - t * 0.05;
        result[nk] = Offset(x, y);
      }
    }

    for (int i = 0; i < netPumps.length; i++) {
      final nk = netPumps[i].nodeKey;
      if (customPins.containsKey(nk)) {
        result[nk] = customPins[nk]!;
      } else {
        final x = 0.42 + i * 0.13;
        result[nk] = Offset(x.clamp(0.32, 0.68), 0.80);
      }
    }

    for (final u in units) {
      if (result.containsKey(u.nodeKey)) continue;
      if (customPins.containsKey(u.nodeKey)) {
        result[u.nodeKey] = customPins[u.nodeKey]!;
        continue;
      }
      switch (u.kind) {
        case 'gas_unit':
          result[u.nodeKey] = const Offset(0.11, 0.42);
          break;
        case 'makeup_pump':
          result[u.nodeKey] = const Offset(0.74, 0.72);
          break;
        case 'electrical_panel':
          result[u.nodeKey] = const Offset(0.89, 0.56);
          break;
        case 'heat_exchanger':
          result[u.nodeKey] = const Offset(0.79, 0.36);
          break;
        case 'water_treatment':
          result[u.nodeKey] = const Offset(0.80, 0.48);
          break;
        default:
          result[u.nodeKey] = const Offset(0.50, 0.50);
      }
    }
    return result;
  }

  /// Геометрия трубопроводов для векторной 2D-схемы.
  Map<TwinPipeKind, List<List<Offset>>> _buildSchematicPipePolylines(
    Map<String, Offset> pins,
  ) {
    final boilers = widget.latest.boilers;
    final firstBoilerX = boilers.isNotEmpty
        ? (pins[boilers.first.nodeKey]?.dx ?? 0.28)
        : 0.28;
    final lastBoilerX = boilers.isNotEmpty
        ? (pins[boilers.last.nodeKey]?.dx ?? 0.66)
        : 0.66;

    return {
      TwinPipeKind.supply: [
        [
          const Offset(0.06, 0.22),
          Offset(firstBoilerX, 0.22),
          Offset(lastBoilerX, 0.18),
          const Offset(0.86, 0.18),
        ],
      ],
      TwinPipeKind.returnPipe: [
        [
          const Offset(0.06, 0.80),
          const Offset(0.42, 0.80),
          const Offset(0.55, 0.80),
          const Offset(0.72, 0.78),
          const Offset(0.88, 0.78),
        ],
      ],
      TwinPipeKind.gas: [
        [
          const Offset(0.06, 0.42),
          const Offset(0.16, 0.42),
          Offset(firstBoilerX, 0.35),
          Offset(lastBoilerX, 0.31),
        ],
      ],
      TwinPipeKind.makeup: [
        [
          const Offset(0.80, 0.53),
          const Offset(0.79, 0.68),
          const Offset(0.74, 0.72),
          const Offset(0.67, 0.78),
        ],
      ],
    };
  }

  /// Hit-test прямо по 3D-корпусам оборудования на фотореалистичном разрезе
  /// (барабаны и горелки котлов 1..N, насосы Н/П, ГРУ, электрощит Э) —
  /// чтобы клик по самому котлу на 3D-рисунке (а не только по круглому пину)
  /// сразу открывал мини-карточку этого агрегата.
  String? _hitTest3DUnitBody(
    Offset localPos,
    Size size,
    Boiler3DSceneLayout layout,
    List<UnitTelemetryModel> boilers,
    Map<String, Offset> pins,
  ) {
    if (size.width <= 0 || size.height <= 0) return null;
    final nx = localPos.dx / size.width;
    final ny = localPos.dy / size.height;

    // 1. Котлы 1..N (эллипс корпуса барабана + зона горелки спереди)
    final hit = layout.boilerAt(Offset(nx, ny));
    if (hit != null && hit < boilers.length) return boilers[hit].nodeKey;

    // 2. Электрощит Э (прямоугольник корпуса у правой стены)
    final elec = widget.latest.electricalPanel;
    if (elec != null && nx >= 0.760 && nx <= 0.835 && ny >= 0.505 && ny <= 0.650) {
      return elec.nodeKey;
    }

    // 3. Сетевые насосы Н-1..Н-K, подпитка П, ГРУ Г
    for (final u in widget.latest.units) {
      if (u.kind == 'boiler' || u.kind == 'electrical_panel') continue;
      final p = pins[u.nodeKey];
      if (p == null) continue;
      final radius = switch (u.kind) {
        'network_pump' => 0.052,
        'makeup_pump' => 0.044,
        'gas_unit' => 0.046,
        'heat_exchanger' || 'water_treatment' => 0.052,
        _ => 0.040,
      };
      final dx = nx - p.dx;
      final dy = ny - p.dy;
      if (dx * dx + dy * dy <= radius * radius) {
        return u.nodeKey;
      }
    }
    return null;
  }

  TwinPipeKind? _hitTestPipes(
    Offset localPos,
    Size size,
    Map<TwinPipeKind, List<List<Offset>>> pipeGroups,
  ) {
    const double thresholdPx = 16.0;
    TwinPipeKind? bestPipe;
    double bestDist = thresholdPx;

    for (final entry in pipeGroups.entries) {
      for (final pts in entry.value) {
        for (int i = 0; i < pts.length - 1; i++) {
          final a = Offset(pts[i].dx * size.width, pts[i].dy * size.height);
          final b = Offset(pts[i + 1].dx * size.width, pts[i + 1].dy * size.height);
          final d = _distPointToSegment(localPos, a, b);
          if (d < bestDist) {
            bestDist = d;
            bestPipe = entry.key;
          }
        }
      }
    }
    return bestPipe;
  }

  static double _distPointToSegment(Offset p, Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final lenSq = dx * dx + dy * dy;
    if (lenSq < 1e-6) return (p - a).distance;
    final t = (((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / lenSq).clamp(0.0, 1.0);
    final proj = Offset(a.dx + t * dx, a.dy + t * dy);
    return (p - proj).distance;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final screenW = MediaQuery.sizeOf(context).width;
    final isCompact = screenW < 640;

    final useCustomImage = widget.config.twinVisualMode == 'custom_image' &&
        widget.config.customSchematicUrl != null &&
        widget.config.customSchematicUrl!.isNotEmpty;
    final groups = Boiler3DSceneLayout.boilerGroups(widget.latest.boilers);
    final use3DCutaway = !useCustomImage && !_schematicMode && groups.isNotEmpty;
    final currentGroup = groups.isEmpty ? 0 : _boilerGroup.clamp(0, groups.length - 1);
    final visibleBoilers = groups.isEmpty ? const <UnitTelemetryModel>[] : groups[currentGroup];
    final sceneUnits = [
      ...visibleBoilers,
      ...widget.latest.units.where((u) => u.kind != 'boiler'),
    ];
    final layout3d = Boiler3DSceneLayout.forBoilerCount(visibleBoilers.length);
    final customPins = _extractCustomPins();
    final pins = use3DCutaway
        ? layout3d.computePins(sceneUnits)
        : _computeSchematicPins(widget.latest.units, customPins);
    final pipeGroups = use3DCutaway
        ? layout3d.pipePaths
        : _buildSchematicPipePolylines(pins);
    final alertEvent = _primaryCriticalEvent;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Главный стеклянный контейнер сцены
        IosGlassCard(
          key: const ValueKey('boiler_digital_twin_canvas_card'),
          borderRadius: 22,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Верхняя панель: кликабельные чипы трубопроводов + переключатель «3D / Схема»
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _PipeLegendChip(
                      color: AppTheme.red(context),
                      label: 'Подача',
                      value: widget.latest.supplyTempC != null
                          ? '${TelemetryFormat.numRu(widget.latest.supplyTempC)}°'
                          : null,
                      selected: _selectedPipe == TwinPipeKind.supply,
                      onTap: () => _selectPipe(TwinPipeKind.supply),
                    ),
                    _PipeLegendChip(
                      color: AppTheme.accent(context),
                      label: 'Обратка',
                      value: widget.latest.returnTempC != null
                          ? '${TelemetryFormat.numRu(widget.latest.returnTempC)}°'
                          : null,
                      selected: _selectedPipe == TwinPipeKind.returnPipe,
                      onTap: () => _selectPipe(TwinPipeKind.returnPipe),
                    ),
                    _PipeLegendChip(
                      color: AppTheme.orange(context),
                      label: 'Газ',
                      value: widget.latest.gasPressureKgf != null
                          ? '${TelemetryFormat.numRu(widget.latest.gasPressureKgf, decimals: 2)} кгс'
                          : null,
                      selected: _selectedPipe == TwinPipeKind.gas,
                      onTap: () => _selectPipe(TwinPipeKind.gas),
                    ),
                    _PipeLegendChip(
                      color: const Color(0xFF0D9488),
                      label: 'Подпитка',
                      value: widget.latest.makeupFlowTH != null
                          ? '${TelemetryFormat.numRu(widget.latest.makeupFlowTH)} т/ч'
                          : null,
                      selected: _selectedPipe == TwinPipeKind.makeup,
                      onTap: () => _selectPipe(TwinPipeKind.makeup),
                    ),
                    if (!useCustomImage && groups.isNotEmpty)
                      _ViewModeTogglePill(
                        is3D: !_schematicMode,
                        onChanged: (is3d) {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _schematicMode = !is3d;
                            _hoveredNodeKey = null;
                            _hoveredPipe = null;
                            final index = groups.indexWhere((g) => g.any((b) => b.nodeKey == _selectedNodeKey));
                            if (index >= 0) _boilerGroup = index;
                          });
                        },
                      ),
                  ],
                ),
              ),

              if (use3DCutaway && groups.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final (index, group) in groups.indexed)
                        ChoiceChip(
                          key: ValueKey('twin_boiler_group_$index'),
                          label: Text('${group.length == 1 ? "Котёл" : "Котлы"} ${group.map((b) => b.boilerNumber ?? b.badge).join(", ")}'),
                          avatar: group.any((b) => b.isFault ||
                              TelemetryAlertResolver.resolveUnitSeverity(b, widget.activeEvents) != null)
                              ? Icon(Icons.warning_amber_rounded, size: 17, color: AppTheme.red(context))
                              : null,
                          selected: index == currentGroup,
                          showCheckmark: false,
                          onSelected: (selected) {
                            if (!selected) return;
                            setState(() {
                              _boilerGroup = index;
                              _selectedNodeKey = null;
                              _hoveredNodeKey = null;
                              _hoveredPipe = null;
                            });
                          },
                        ),
                    ],
                  ),
                ),

              // Интерактивное 3D / 2D полотно котельной (точное 16:9 в 3D — 0 дрейфа пинов!)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: AspectRatio(
                  aspectRatio: use3DCutaway
                      ? Boiler3DSceneLayout.aspectRatio
                      : (isCompact ? 4 / 3 : 16 / 9),
                  child: LayoutBuilder(
                    builder: (ctx, constraints) {
                      final size = Size(constraints.maxWidth, constraints.maxHeight);
                      final pinSize = use3DCutaway
                          ? (size.width * 0.036).clamp(24.0, 38.0)
                          : (isCompact ? 30.0 : 36.0);
                      final showInlineOverlayAlert = screenW >= 720 &&
                          alertEvent != null &&
                          _selectedUnit == null &&
                          _selectedPipe == null;

                      return MouseRegion(
                        cursor: (_hoveredPipe != null || _hoveredNodeKey != null)
                            ? SystemMouseCursors.click
                            : SystemMouseCursors.basic,
                        onHover: (ev) {
                          final bodyHit = use3DCutaway
                              ? _hitTest3DUnitBody(ev.localPosition, size, layout3d, visibleBoilers, pins)
                              : null;
                          final pipeHit = bodyHit == null
                              ? _hitTestPipes(ev.localPosition, size, pipeGroups)
                              : null;
                          if (bodyHit != _hoveredNodeKey || pipeHit != _hoveredPipe) {
                            setState(() {
                              _hoveredNodeKey = bodyHit;
                              _hoveredPipe = pipeHit;
                            });
                          }
                        },
                        onExit: (_) {
                          if (_hoveredPipe != null || _hoveredNodeKey != null) {
                            setState(() {
                              _hoveredPipe = null;
                              _hoveredNodeKey = null;
                            });
                          }
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (details) {
                            final bodyHit = use3DCutaway
                                ? _hitTest3DUnitBody(details.localPosition, size, layout3d, visibleBoilers, pins)
                                : null;
                            if (bodyHit != null) {
                              _selectNode(bodyHit);
                              return;
                            }
                            final pipeHit = _hitTestPipes(details.localPosition, size, pipeGroups);
                            if (pipeHit != null) {
                              _selectPipe(pipeHit);
                            } else {
                              _clearSelection();
                            }
                          },
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Stack(
                              clipBehavior: Clip.hardEdge,
                              children: [
                                // 1. Фон: кастомный URL / фотореалистичный 3D-разрез / векторная схема
                                if (useCustomImage)
                                  Positioned.fill(
                                    child: InteractiveViewer(
                                      minScale: 1.0,
                                      maxScale: 4.0,
                                      child: Image.network(
                                        widget.config.customSchematicUrl!,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, _, _) => _buildVectorHall(size, pins, pipeGroups, isDark),
                                      ),
                                    ),
                                  )
                                else if (use3DCutaway)
                                  Positioned.fill(
                                    child: _build3DCutawayScene(size, layout3d, isDark, visibleBoilers, pins),
                                  )
                                else
                                  Positioned.fill(
                                    child: _buildVectorHall(size, pins, pipeGroups, isDark),
                                  ),

                                // 2. Стеклянный статус-бейдж в правом верхнем небе 3D-сцены
                                if (use3DCutaway && size.width >= 440)
                                  Positioned(
                                    top: 10,
                                    right: 10,
                                    child: IgnorePointer(
                                      child: _SceneTopStatusBadge(latest: widget.latest),
                                    ),
                                  ),

                                // 3. Интерактивные пины узлов (Г, 1..N, Н, Н, П, Э)
                                for (final unit in widget.latest.units)
                                  if (pins.containsKey(unit.nodeKey))
                                    _buildUnitPin(
                                      context: context,
                                      unit: unit,
                                      normPos: pins[unit.nodeKey]!,
                                      canvasSize: size,
                                      pinSize: pinSize,
                                      on3DPhoto: use3DCutaway,
                                    ),

                                // 4. Hover-тултип узла или трубы (на Desktop/Web)
                                if (!isCompact &&
                                    _selectedNodeKey == null &&
                                    _selectedPipe == null &&
                                    (_hoveredNodeKey != null || _hoveredPipe != null))
                                  _buildHoverTooltip(context, size, pins),

                                // 5. Стеклянный алерт-баннер активной аварии (внутри полотна, слева внизу, никогда не режется!)
                                if (showInlineOverlayAlert && !_alertCollapsed)
                                  Positioned(
                                    left: 12,
                                    bottom: 12,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {},
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: (size.width * 0.41).clamp(240.0, 380.0),
                                          maxHeight: (size.height * 0.56).clamp(150.0, 260.0),
                                        ),
                                        child: _TwinAlertGlassBanner(
                                          event: alertEvent,
                                          overlayOnPhoto: use3DCutaway,
                                          onDismiss: () => setState(() => _alertCollapsed = true),
                                          onAction: widget.onCreateOrOpenIncident == null
                                              ? null
                                              : () => widget.onCreateOrOpenIncident!(alertEvent),
                                        ),
                                      ),
                                    ),
                                  )
                                else if (showInlineOverlayAlert && _alertCollapsed)
                                  Positioned(
                                    left: 12,
                                    bottom: 12,
                                    child: _CollapsedAlertChip(
                                      event: alertEvent,
                                      onExpand: () => setState(() => _alertCollapsed = false),
                                    ),
                                  ),

                                // 6. Плавающий поповер узла или трубы на широком экране
                                if (!isCompact && _selectedUnit != null)
                                  Positioned(
                                    left: _popoverLeft(pins[_selectedUnit!.nodeKey], size.width),
                                    top: 12,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {},
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: math.min(382.0, size.width - 24),
                                        ),
                                        child: TwinNodePopoverCard(
                                          unit: _selectedUnit!,
                                          activeEvent: TelemetryAlertResolver.matchEventForUnit(
                                            _selectedUnit!,
                                            widget.activeEvents,
                                          ),
                                          onClose: _clearSelection,
                                          onShowTrend: widget.onShowTrend == null
                                              ? null
                                              : () => widget.onShowTrend!(
                                                    _selectedUnit!.nodeKey,
                                                    _selectedUnit!.label,
                                                  ),
                                          onOpenPassport: widget.onOpenUnitPassport == null
                                              ? null
                                              : () => widget.onOpenUnitPassport!(_selectedUnit!),
                                        ),
                                      ),
                                    ),
                                  )
                                else if (!isCompact && _selectedPipe != null)
                                  Positioned(
                                    left: ((size.width - math.min(360.0, size.width - 24)) / 2)
                                        .clamp(12.0, math.max(12.0, size.width - 24)),
                                    top: 14,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {},
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: math.min(360.0, size.width - 24),
                                        ),
                                        child: TwinPipePopoverCard(
                                          pipe: _selectedPipe!,
                                          latest: widget.latest,
                                          onClose: _clearSelection,
                                          onShowTrend: widget.onShowTrend == null
                                              ? null
                                              : () => widget.onShowTrend!(
                                                    _selectedPipe!.trendNodeKey,
                                                    _selectedPipe!.title,
                                                  ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

              // Короткая подсказка взаимодействия внизу полотна
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 9),
                child: Text(
                  use3DCutaway && groups.length > 1
                      ? 'Нажмите на котёл, насос или трубу. Остальные котлы доступны в группах над разрезом.'
                      : groups.isEmpty
                      ? 'Нажмите на оборудование или трубу, чтобы открыть показания'
                      : widget.latest.boilers.length <= 1
                      ? 'Нажмите на котёл (1), насосы (Н, П), ГРУ (Г), щит (Э) или на саму трубу'
                      : 'Нажмите на котёл (1–${widget.latest.boilers.length}), насосы (Н, П), ГРУ (Г), щит (Э) или на саму трубу',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    color: onSurface.withValues(alpha: 0.56),
                  ),
                ),
              ),
            ],
          ),
        ),

        // На узком смартфоне (< 640 px) поповер и алерт рендерятся строго ПОД 3D-сценой без перекрытия пинов!
        if (isCompact && _selectedUnit != null) ...[
          const SizedBox(height: 10),
          Center(
            child: TwinNodePopoverCard(
              unit: _selectedUnit!,
              activeEvent: TelemetryAlertResolver.matchEventForUnit(
                _selectedUnit!,
                widget.activeEvents,
              ),
              onClose: _clearSelection,
              onShowTrend: widget.onShowTrend == null
                  ? null
                  : () => widget.onShowTrend!(_selectedUnit!.nodeKey, _selectedUnit!.label),
              onOpenPassport: widget.onOpenUnitPassport == null
                  ? null
                  : () => widget.onOpenUnitPassport!(_selectedUnit!),
            ),
          ),
        ] else if (isCompact && _selectedPipe != null) ...[
          const SizedBox(height: 10),
          Center(
            child: TwinPipePopoverCard(
              pipe: _selectedPipe!,
              latest: widget.latest,
              onClose: _clearSelection,
              onShowTrend: widget.onShowTrend == null
                  ? null
                  : () => widget.onShowTrend!(_selectedPipe!.trendNodeKey, _selectedPipe!.title),
            ),
          ),
        ],

        if (screenW < 720 && alertEvent != null) ...[
          const SizedBox(height: 10),
          _TwinAlertGlassBanner(
            event: alertEvent,
            overlayOnPhoto: false,
            onAction: widget.onCreateOrOpenIncident == null
                ? null
                : () => widget.onCreateOrOpenIncident!(alertEvent),
          ),
        ],
      ],
    );
  }

  double _popoverLeft(Offset? pinNorm, double canvasWidth) {
    final maxPopW = math.min(382.0, canvasWidth - 24);
    if (pinNorm == null) return 12;
    if (pinNorm.dx >= 0.5) {
      return 12;
    }
    return (canvasWidth - maxPopW - 12).clamp(12.0, math.max(12.0, canvasWidth - maxPopW));
  }

  /// Фотореалистичный 3D-разрез котельной + живые анимированные эффекты поверх него.
  Widget _build3DCutawayScene(
    Size size,
    Boiler3DSceneLayout layout,
    bool isDark,
    List<UnitTelemetryModel> boilers,
    Map<String, Offset> pins,
  ) {
    final activePaths = layout.activePaths(boilers, online: widget.latest.isOnline);
    return Stack(
      key: ValueKey('boiler_twin_3d_scene_v${layout.variantCount}'),
      fit: StackFit.expand,
      children: [
        // 1. Базовый фотореалистичный 3D-разрез котельной (1 / 2 / 3 / 4 котла)
        Image.asset(
          layout.assetPath,
          fit: BoxFit.fill,
          gaplessPlayback: true,
          filterQuality: FilterQuality.high,
          errorBuilder: (_, _, _) => _buildVectorHall(
            size,
            _computeSchematicPins(widget.latest.units, const {}),
            _buildSchematicPipePolylines(
              _computeSchematicPins(widget.latest.units, const {}),
            ),
            isDark,
          ),
        ),

        // 2. Мягкое тонирование для тёмной темы (чтобы светлый 3D-зал не слепил в темноте)
        if (isDark)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.14),
                    Colors.black.withValues(alpha: 0.06),
                    Colors.black.withValues(alpha: 0.16),
                  ],
                ),
              ),
            ),
          ),

        // 3. Живой слой телеметрии: свечение аварийных котлов, факелы горелок,
        //    мягкий поток вдоль 3D-труб и подсветка выбранного/наведённого контура
        IgnorePointer(
          child: AnimatedBuilder(
            animation: Listenable.merge([_flowCtrl, _pulseCtrl]),
            builder: (context, _) {
              return CustomPaint(
                size: size,
                painter: _Boiler3DLiveOverlayPainter(
                  latest: widget.latest,
                  activeEvents: widget.activeEvents,
                  layout: layout,
                  pins: pins,
                  boilers: boilers,
                  activePaths: activePaths,
                  flowPhase: _flowCtrl.value,
                  pulsePhase: _pulseCtrl.value,
                  selectedPipe: _selectedPipe,
                  hoveredPipe: _hoveredPipe,
                  selectedNodeKey: _selectedNodeKey,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildVectorHall(
    Size size,
    Map<String, Offset> pins,
    Map<TwinPipeKind, List<List<Offset>>> pipes,
    bool isDark,
  ) {
    return AnimatedBuilder(
      animation: Listenable.merge([_flowCtrl, _pulseCtrl]),
      builder: (context, _) {
        return CustomPaint(
          size: size,
          painter: _BoilerHall25DPainter(
            latest: widget.latest,
            pins: pins,
            pipes: pipes,
            isDark: isDark,
            flowPhase: _flowCtrl.value,
            pulsePhase: _pulseCtrl.value,
            selectedPipe: _selectedPipe,
            hoveredPipe: _hoveredPipe,
            selectedNodeKey: _selectedNodeKey,
          ),
        );
      },
    );
  }

  Widget _buildUnitPin({
    required BuildContext context,
    required UnitTelemetryModel unit,
    required Offset normPos,
    required Size canvasSize,
    required double pinSize,
    required bool on3DPhoto,
  }) {
    final brightness = Theme.of(context).brightness;
    final isSelected = _selectedNodeKey == unit.nodeKey;
    final isHovered = _hoveredNodeKey == unit.nodeKey;
    final alertSeverity = TelemetryAlertResolver.resolveUnitSeverity(unit, widget.activeEvents);
    final isAlertCritical = alertSeverity == 'critical';
    final isAlertWarning = alertSeverity == 'warning';

    final Color pinColor;
    if (isAlertCritical) {
      pinColor = const Color(0xFFEF4444);
    } else if (isAlertWarning) {
      pinColor = const Color(0xFFF59E0B);
    } else if (unit.state == 'running') {
      pinColor = on3DPhoto
          ? const Color(0xFF14B8A6)
          : TelemetryFormat.statusColor('running', brightness);
    } else if (unit.state == 'standby') {
      pinColor = const Color(0xFF2563EB);
    } else {
      pinColor = const Color(0xFF64748B);
    }

    final cx = normPos.dx * canvasSize.width;
    final cy = normPos.dy * canvasSize.height;
    final ringSize = pinSize + (isAlertCritical || isAlertWarning || isSelected ? 18 : 12);

    return Positioned(
      left: (cx - ringSize / 2).clamp(0.0, math.max(0.0, canvasSize.width - ringSize)),
      top: (cy - ringSize / 2).clamp(0.0, math.max(0.0, canvasSize.height - ringSize)),
      width: ringSize,
      height: ringSize,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hoveredNodeKey = unit.nodeKey),
        onExit: (_) {
          if (_hoveredNodeKey == unit.nodeKey) {
            setState(() => _hoveredNodeKey = null);
          }
        },
        child: GestureDetector(
          key: ValueKey('twin_pin_${unit.nodeKey}'),
          onTap: () => _selectNode(unit.nodeKey),
          child: AnimatedBuilder(
            animation: _pulseCtrl,
            builder: (ctx, child) {
              final shouldPulse = isAlertCritical || isAlertWarning || isSelected;
              final scale = shouldPulse ? (0.85 + 0.25 * _pulseCtrl.value) : 1.0;
              return Stack(
                alignment: Alignment.center,
                children: [
                  if (shouldPulse || isHovered)
                    Transform.scale(
                      scale: scale,
                      child: Container(
                        width: ringSize,
                        height: ringSize,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: pinColor.withValues(
                            alpha: isAlertCritical ? 0.30 : (isAlertWarning || isSelected ? 0.22 : 0.14),
                          ),
                          border: Border.all(
                            color: pinColor.withValues(
                              alpha: isAlertCritical ? 0.78 : (isAlertWarning ? 0.62 : 0.42),
                            ),
                            width: isAlertCritical ? 2.0 : 1.3,
                          ),
                        ),
                      ),
                    ),
                  child!,
                ],
              );
            },
            child: AnimatedScale(
              duration: const Duration(milliseconds: 140),
              scale: (isSelected || isHovered) ? 1.13 : 1.0,
              child: Container(
                key: ValueKey('twin_pin_circle_${unit.nodeKey}_${alertSeverity ?? unit.state}'),
                width: pinSize,
                height: pinSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color.lerp(pinColor, Colors.white, 0.14)!,
                      pinColor,
                      Color.lerp(pinColor, Colors.black, 0.14)!,
                    ],
                  ),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: isSelected ? 1.0 : 0.92),
                    width: isSelected ? 2.6 : 1.8,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: on3DPhoto ? 0.34 : 0.20),
                      blurRadius: isSelected ? 12 : 7,
                      offset: const Offset(0, 2.5),
                    ),
                    if (isAlertCritical || isAlertWarning || isSelected)
                      BoxShadow(
                        color: pinColor.withValues(alpha: 0.56),
                        blurRadius: 12,
                        spreadRadius: 1,
                      ),
                  ],
                ),
                child: Text(
                  unit.badge,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: pinSize * 0.43,
                    fontWeight: FontWeight.w800,
                    height: 1.0,
                    shadows: [
                      Shadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        blurRadius: 2,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHoverTooltip(
    BuildContext context,
    Size canvasSize,
    Map<String, Offset> pins,
  ) {
    String? text;
    Offset? anchor;
    if (_hoveredNodeKey != null) {
      for (final u in widget.latest.units) {
        if (u.nodeKey == _hoveredNodeKey) {
          text = '${u.label} · ${u.stateLabel}';
          final p = pins[u.nodeKey];
          if (p != null) {
            anchor = Offset(p.dx * canvasSize.width, p.dy * canvasSize.height - 36);
          }
          break;
        }
      }
    } else if (_hoveredPipe != null) {
      text = _hoveredPipe!.title;
      anchor = Offset(canvasSize.width * 0.5, 18);
    }
    if (text == null || anchor == null) return const SizedBox.shrink();

    const estW = 210.0;
    return Positioned(
      left: (anchor.dx - estW / 2).clamp(10.0, math.max(10.0, canvasSize.width - estW - 10)),
      top: anchor.dy.clamp(8.0, math.max(8.0, canvasSize.height - 40)),
      child: IgnorePointer(
        child: IosMapLiquidGlass(
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Живой анимированный слой поверх фотореалистичного 3D-разреза:
/// - Мягкое изометрическое красное/янтарное свечение аварийных котлов прямо на барабане;
/// - Лёгкое тёплое дыхание факела на красных горелках работающих котлов;
/// - Деликатные бегущие импульсы потока вдоль реальных 3D-труб;
/// - Яркая неоновая подсветка контура при наведении/клике по трубе.
class _Boiler3DLiveOverlayPainter extends CustomPainter {
  final BoilerTelemetryLatestModel latest;
  final List<BoilerTelemetryEventModel> activeEvents;
  final Boiler3DSceneLayout layout;
  final List<UnitTelemetryModel> boilers;
  final Map<TwinPipeKind, List<List<Offset>>> activePaths;
  final Map<String, Offset> pins;
  final double flowPhase;
  final double pulsePhase;
  final TwinPipeKind? selectedPipe;
  final TwinPipeKind? hoveredPipe;
  final String? selectedNodeKey;

  const _Boiler3DLiveOverlayPainter({
    required this.latest,
    required this.activeEvents,
    required this.layout,
    required this.boilers,
    required this.activePaths,
    required this.pins,
    required this.flowPhase,
    required this.pulsePhase,
    required this.selectedPipe,
    required this.hoveredPipe,
    required this.selectedNodeKey,
  });

  String? _resolvePipeAlert(TwinPipeKind kind) {
    String? best;
    for (final ev in activeEvents) {
      if (!ev.isActive) continue;
      final matches = switch (kind) {
        TwinPipeKind.returnPipe || TwinPipeKind.makeup =>
          ev.eventCode == 'network_leak_suspected' ||
              ev.nodeKey == 'pipe_return' ||
              ev.nodeKey == 'pipe_makeup',
        TwinPipeKind.supply =>
          ev.nodeKey == 'pipe_supply' ||
              ev.eventCode == 'low_delta_p' ||
              ev.eventCode == 'supply_temp_undercool' ||
              ev.eventCode == 'supply_temp_overheat',
        TwinPipeKind.gas =>
          ev.nodeKey == 'gas_unit' ||
              ev.nodeKey == 'pipe_gas' ||
              ev.eventCode == 'gas_pressure_low' ||
              ev.eventCode == 'gas_pressure_high' ||
              ev.eventCode == 'gas_leak_alarm',
      };
      if (matches) {
        if (best == null || (ev.severity == 'critical' && best != 'critical')) {
          best = ev.severity;
        }
      }
    }
    return best;
  }

  Offset _pt(Offset norm, Size s) => Offset(norm.dx * s.width, norm.dy * s.height);

  Path _buildPath(List<Offset> normPts, Size size) {
    final path = Path();
    if (normPts.isEmpty) return path;
    final first = _pt(normPts.first, size);
    path.moveTo(first.dx, first.dy);
    for (int i = 1; i < normPts.length; i++) {
      final p = _pt(normPts[i], size);
      path.lineTo(p.dx, p.dy);
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final hasAnyFlow = latest.isOnline && (latest.supplyFlowTH ?? 0) > 0.1 &&
        boilers.any((b) => b.isRunning);
    final hasGasFlow = latest.isOnline && latest.gasValveOpen != false &&
        (latest.gasFlowM3H ?? 0) > 0 &&
        boilers.any((b) => b.flameOn == true);
    final hasMakeupFlow = latest.isOnline && (latest.makeupFlowTH ?? 0) > 0.3;

    // 1. Подсветка, аварийное свечение и мягкий поток по 3D-трубопроводам
    _paintPipeOverlay(
      canvas,
      size,
      TwinPipeKind.supply,
      const Color(0xFFFF3B30),
      flowing: hasAnyFlow,
      pulseColor: const Color(0xFFFFE4E2),
      alertSeverity: _resolvePipeAlert(TwinPipeKind.supply),
    );
    _paintPipeOverlay(
      canvas,
      size,
      TwinPipeKind.returnPipe,
      const Color(0xFF38BDF8),
      flowing: hasAnyFlow,
      pulseColor: const Color(0xFFE0F2FE),
      alertSeverity: _resolvePipeAlert(TwinPipeKind.returnPipe),
    );
    _paintPipeOverlay(
      canvas,
      size,
      TwinPipeKind.gas,
      const Color(0xFFFACC15),
      flowing: hasGasFlow,
      pulseColor: const Color(0xFFFEF9C3),
      alertSeverity: _resolvePipeAlert(TwinPipeKind.gas),
    );
    _paintPipeOverlay(
      canvas,
      size,
      TwinPipeKind.makeup,
      const Color(0xFF2DD4BF),
      flowing: hasMakeupFlow,
      pulseColor: const Color(0xFFCCFBF1),
      alertSeverity: _resolvePipeAlert(TwinPipeKind.makeup),
    );

    // 2. Аварийное красное / янтарное свечение на барабане котла и факелы горелок
    for (int i = 0; i < boilers.length; i++) {
      final boiler = boilers[i];
      final slot = layout.slotForBoiler(i, boilers.length);
      final drum = _pt(slot.drumCenter, size);
      final sev = TelemetryAlertResolver.resolveUnitSeverity(boiler, activeEvents);

      if (sev != null) {
        final glowColor = sev == 'critical'
            ? const Color(0xFFEF4444)
            : const Color(0xFFF59E0B);
        final rw = slot.glowSize.width * size.width * (0.94 + 0.12 * pulsePhase);
        final rh = slot.glowSize.height * size.height * (0.94 + 0.12 * pulsePhase);
        canvas.save();
        canvas.translate(drum.dx, drum.dy);
        canvas.rotate(0.56);
        final rect = Rect.fromCenter(center: Offset.zero, width: rw, height: rh * 0.72);
        canvas.drawOval(
          rect,
          Paint()
            ..shader = RadialGradient(
              colors: [
                glowColor.withValues(alpha: 0.48 + 0.18 * pulsePhase),
                glowColor.withValues(alpha: 0.22 + 0.08 * pulsePhase),
                glowColor.withValues(alpha: 0.0),
              ],
              stops: const [0.0, 0.58, 1.0],
            ).createShader(rect),
        );
        canvas.restore();
      } else if (latest.isOnline && latest.gasValveOpen != false && boiler.isRunning && boiler.flameOn == true) {
        final burner = _pt(slot.burnerCenter, size);
        final r = (size.width * 0.022).clamp(10.0, 26.0) * (0.9 + 0.18 * pulsePhase);
        final burnerRect = Rect.fromCircle(center: burner, radius: r);
        canvas.drawCircle(
          burner,
          r,
          Paint()
            ..shader = RadialGradient(
              colors: [
                const Color(0xFFFDE047).withValues(alpha: 0.42 + 0.18 * pulsePhase),
                const Color(0xFFF97316).withValues(alpha: 0.22),
                Colors.transparent,
              ],
            ).createShader(burnerRect),
        );
      }

      if (selectedNodeKey == boiler.nodeKey) {
        final r = (size.width * 0.068).clamp(28.0, 66.0);
        canvas.drawCircle(
          drum,
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..color = Colors.white.withValues(alpha: 0.55 + 0.25 * pulsePhase)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
        );
      }
    }

    // 3. Аварийное красное/янтарное объёмное свечение на вспомогательных узлах (П, Н, Г, Э)
    for (final unit in latest.units) {
      if (unit.kind == 'boiler') continue;
      final sev = TelemetryAlertResolver.resolveUnitSeverity(unit, activeEvents);
      if (sev == null) continue;
      final norm = pins[unit.nodeKey];
      if (norm == null) continue;
      final center = _pt(norm, size);
      final glowColor = sev == 'critical'
          ? const Color(0xFFEF4444)
          : const Color(0xFFF59E0B);
      final radius = (size.width * 0.056).clamp(24.0, 64.0) * (0.90 + 0.16 * pulsePhase);
      final rect = Rect.fromCircle(center: center, radius: radius);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              glowColor.withValues(alpha: 0.44 + 0.18 * pulsePhase),
              glowColor.withValues(alpha: 0.18 + 0.08 * pulsePhase),
              glowColor.withValues(alpha: 0.0),
            ],
          ).createShader(rect),
      );
    }
  }

  void _paintPipeOverlay(
    Canvas canvas,
    Size size,
    TwinPipeKind kind,
    Color glowColor, {
    required bool flowing,
    required Color pulseColor,
    String? alertSeverity,
  }) {
    final groups = layout.pipePaths[kind];
    if (groups == null || groups.isEmpty) return;
    final isHighlighted = selectedPipe == kind || hoveredPipe == kind;
    final scale = (size.width / 1100.0).clamp(0.55, 1.15);

    if (isHighlighted || alertSeverity != null) {
      for (final normPts in groups) {
        if (normPts.length < 2) continue;
        final path = _buildPath(normPts, size);

        if (alertSeverity != null) {
          final alertColor = alertSeverity == 'critical'
              ? const Color(0xFFEF4444)
              : const Color(0xFFF59E0B);
          canvas.drawPath(
            path,
            Paint()
              ..color = alertColor.withValues(alpha: 0.30 + 0.24 * pulsePhase)
              ..style = PaintingStyle.stroke
              ..strokeWidth = (15.0 + 3.0 * pulsePhase) * scale
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
          );
        }

        if (isHighlighted) {
          canvas.drawPath(
            path,
            Paint()
              ..color = glowColor.withValues(alpha: 0.46)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 14.0 * scale
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
          );
          canvas.drawPath(
            path,
            Paint()
              ..color = Colors.white.withValues(alpha: 0.80)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3.2 * scale
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round,
          );
        }
      }
    }
    if (flowing) {
      for (final points in activePaths[kind] ?? const <List<Offset>>[]) {
        final path = _buildPath(points, size);
        final dashPaint = Paint()
          ..color = pulseColor.withValues(alpha: isHighlighted ? 0.92 : 0.54)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (isHighlighted ? 3.8 : 2.5) * scale
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5);

        for (final metric in path.computeMetrics()) {
          final len = metric.length;
          if (len < 16) continue;
          final step = 46.0 * scale;
          final dashLen = 11.0 * scale;
          final offset = (flowPhase * step) % step;
          for (double d = offset; d < len - 4; d += step) {
            final seg = metric.extractPath(d, math.min(len, d + dashLen));
            canvas.drawPath(seg, dashPaint);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _Boiler3DLiveOverlayPainter oldDelegate) =>
      oldDelegate.flowPhase != flowPhase ||
      oldDelegate.pulsePhase != pulsePhase ||
      oldDelegate.latest != latest ||
      oldDelegate.activeEvents != activeEvents ||
      oldDelegate.layout != layout ||
      oldDelegate.boilers != boilers ||
      oldDelegate.selectedPipe != selectedPipe ||
      oldDelegate.hoveredPipe != hoveredPipe ||
      oldDelegate.selectedNodeKey != selectedNodeKey;
}

/// Компактный переключатель «3D | Схема» в стиле iOS Segmented Control.
class _ViewModeTogglePill extends StatelessWidget {
  final bool is3D;
  final ValueChanged<bool> onChanged;

  const _ViewModeTogglePill({
    required this.is3D,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final accent = AppTheme.accent(context);

    Widget btn({
      required Key key,
      required String label,
      required bool active,
      required VoidCallback onTap,
    }) {
      return GestureDetector(
        key: key,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: active
                ? (isDark ? accent.withValues(alpha: 0.85) : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            boxShadow: active && !isDark
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.10),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.2,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              color: active
                  ? (isDark ? Colors.white : accent)
                  : onSurface.withValues(alpha: 0.62),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: onSurface.withValues(alpha: isDark ? 0.10 : 0.065),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          btn(
            key: const ValueKey('twin_mode_toggle_3d'),
            label: '3D',
            active: is3D,
            onTap: () => onChanged(true),
          ),
          btn(
            key: const ValueKey('twin_mode_toggle_schematic'),
            label: 'Схема',
            active: !is3D,
            onTap: () => onChanged(false),
          ),
        ],
      ),
    );
  }
}

/// Плашка состояния (`• АВАРИЯ` / `• ВНИМАНИЕ` / `• В НОРМЕ`) в правом верхнем углу 3D-сцены.
class _SceneTopStatusBadge extends StatelessWidget {
  final BoilerTelemetryLatestModel latest;

  const _SceneTopStatusBadge({required this.latest});

  @override
  Widget build(BuildContext context) {
    final isCrit = latest.overallStatus == 'critical';
    final isWarn = latest.overallStatus == 'warning';
    final isOffline = !latest.isOnline || latest.overallStatus == 'offline';

    final Color dotColor;
    final String text;
    if (isCrit) {
      dotColor = const Color(0xFFDC2626);
      text = 'АВАРИЯ';
    } else if (isWarn) {
      dotColor = const Color(0xFFD97706);
      text = 'ВНИМАНИЕ';
    } else if (isOffline) {
      dotColor = const Color(0xFF64748B);
      text = 'ОФЛАЙН';
    } else {
      dotColor = const Color(0xFF059669);
      text = 'ШТАТНО';
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5.5),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.86),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: dotColor.withValues(alpha: 0.28),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.12),
                blurRadius: 10,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7.5,
                height: 7.5,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: dotColor.withValues(alpha: 0.5),
                      blurRadius: 5,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text(
                text,
                style: TextStyle(
                  color: dotColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CollapsedAlertChip extends StatelessWidget {
  final BoilerTelemetryEventModel event;
  final VoidCallback onExpand;

  const _CollapsedAlertChip({
    required this.event,
    required this.onExpand,
  });

  @override
  Widget build(BuildContext context) {
    final isCrit = event.severity == 'critical';
    final bg = isCrit ? const Color(0xFF991B1B) : const Color(0xFFB45309);
    return Material(
      color: bg.withValues(alpha: 0.90),
      borderRadius: BorderRadius.circular(14),
      elevation: 4,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onExpand,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isCrit ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
                size: 16,
                color: Colors.white,
              ),
              const SizedBox(width: 6),
              Text(
                event.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.unfold_more_rounded, size: 15, color: Colors.white70),
            ],
          ),
        ),
      ),
    );
  }
}

class _PipeLegendChip extends StatelessWidget {
  final Color color;
  final String label;
  final String? value;
  final bool selected;
  final VoidCallback onTap;

  const _PipeLegendChip({
    required this.color,
    required this.label,
    this.value,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 4.5),
          decoration: BoxDecoration(
            color: selected
                ? color.withValues(alpha: isDark ? 0.28 : 0.16)
                : onSurface.withValues(alpha: isDark ? 0.06 : 0.045),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected ? color.withValues(alpha: 0.65) : Colors.transparent,
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  value != null ? '$label $value' : label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.2,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? (isDark ? Colors.white : color) : onSurface.withValues(alpha: 0.85),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TwinAlertGlassBanner extends StatelessWidget {
  final BoilerTelemetryEventModel event;
  final bool overlayOnPhoto;
  final VoidCallback? onDismiss;
  final VoidCallback? onAction;

  const _TwinAlertGlassBanner({
    required this.event,
    this.overlayOnPhoto = false,
    this.onDismiss,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final isCrit = event.severity == 'critical';
    final bgColor = overlayOnPhoto
        ? (isCrit ? const Color(0xFF991B1B) : const Color(0xFFB45309))
        : (isCrit ? AppTheme.red(context) : AppTheme.orange(context));

    return ClipRRect(
      key: ValueKey('twin_alert_banner_${event.id}'),
      borderRadius: BorderRadius.circular(18),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          decoration: BoxDecoration(
            color: bgColor.withValues(alpha: overlayOnPhoto ? 0.86 : 0.92),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.22),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        isCrit ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
                        size: 17,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        event.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.2,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.15,
                        ),
                      ),
                    ),
                    if (onDismiss != null) ...[
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: onDismiss,
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(Icons.close_rounded, size: 16, color: Colors.white70),
                        ),
                      ),
                    ],
                  ],
                ),
                if (event.description != null && event.description!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    event.description!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.92),
                      fontSize: 11.4,
                      height: 1.28,
                    ),
                  ),
                ],
                if (event.recommendation != null && event.recommendation!.isNotEmpty) ...[
                  const SizedBox(height: 7),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6.5),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.24),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Text(
                      'Рекомендация: ${event.recommendation}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.2,
                        fontWeight: FontWeight.w600,
                        height: 1.28,
                      ),
                    ),
                  ),
                ],
                if (onAction != null) ...[
                  const SizedBox(height: 7),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Material(
                      color: Colors.white.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: onAction,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                event.linkedIncidentId != null
                                    ? Icons.open_in_new_rounded
                                    : Icons.add_alert_rounded,
                                size: 13.5,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                event.linkedIncidentId != null
                                    ? 'Инцидент #${event.linkedIncidentId}'
                                    : 'Создать инцидент',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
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
          ),
        ),
      ),
    );
  }
}

/// Минималистичная векторная 2D-мнемосхема котельной (альтернативный режим «Схема»).
class _BoilerHall25DPainter extends CustomPainter {
  final BoilerTelemetryLatestModel latest;
  final Map<String, Offset> pins;
  final Map<TwinPipeKind, List<List<Offset>>> pipes;
  final bool isDark;
  final double flowPhase;
  final double pulsePhase;
  final TwinPipeKind? selectedPipe;
  final TwinPipeKind? hoveredPipe;
  final String? selectedNodeKey;

  const _BoilerHall25DPainter({
    required this.latest,
    required this.pins,
    required this.pipes,
    required this.isDark,
    required this.flowPhase,
    required this.pulsePhase,
    required this.selectedPipe,
    required this.hoveredPipe,
    required this.selectedNodeKey,
  });

  Offset _pt(Offset norm, Size s) => Offset(norm.dx * s.width, norm.dy * s.height);

  @override
  void paint(Canvas canvas, Size size) {
    final bgGrad = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: isDark
          ? const [Color(0xFF101829), Color(0xFF162137)]
          : const [Color(0xFFF3F6FC), Color(0xFFE9EFF8)],
    );
    canvas.drawRect(Offset.zero & size, Paint()..shader = bgGrad.createShader(Offset.zero & size));

    final floorRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(size.width * 0.04, size.height * 0.14, size.width * 0.96, size.height * 0.90),
      const Radius.circular(18),
    );
    canvas.drawRRect(
      floorRect,
      Paint()
        ..color = isDark
            ? Colors.white.withValues(alpha: 0.035)
            : Colors.white.withValues(alpha: 0.72),
    );
    canvas.drawRRect(
      floorRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.07),
    );

    final gridPaint = Paint()
      ..color = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.035)
      ..strokeWidth = 0.8;
    for (int i = 1; i < 10; i++) {
      final x = size.width * (0.04 + 0.92 * i / 10);
      canvas.drawLine(Offset(x, size.height * 0.14), Offset(x, size.height * 0.90), gridPaint);
    }
    for (int j = 1; j < 6; j++) {
      final y = size.height * (0.14 + 0.76 * j / 6);
      canvas.drawLine(Offset(size.width * 0.04, y), Offset(size.width * 0.96, y), gridPaint);
    }

    _drawChimney(canvas, Offset(size.width * 0.24, size.height * 0.14), size);
    _drawChimney(canvas, Offset(size.width * 0.62, size.height * 0.14), size);
    _drawTank(canvas, size);
    _drawElectricalCabinet(canvas, size);

    final hasAnyFlow = latest.isOnline && (latest.supplyFlowTH ?? 0) > 0.1 &&
        latest.boilers.any((b) => b.isRunning);
    final hasGasFlow = latest.isOnline && latest.gasValveOpen != false &&
        (latest.gasFlowM3H ?? 0) > 0 &&
        latest.boilers.any((b) => b.flameOn == true);
    final hasMakeupFlow = latest.isOnline && (latest.makeupFlowTH ?? 0) > 0.3;

    _drawPipe(
      canvas,
      size,
      TwinPipeKind.supply,
      isDark ? const Color(0xFFFF453A) : const Color(0xFFEF4444),
      width: 7.5,
      flowing: hasAnyFlow,
    );
    _drawPipe(
      canvas,
      size,
      TwinPipeKind.gas,
      isDark ? const Color(0xFFFFB300) : const Color(0xFFF59E0B),
      width: 5.5,
      flowing: hasGasFlow,
    );
    _drawPipe(
      canvas,
      size,
      TwinPipeKind.makeup,
      const Color(0xFF14B8A6),
      width: 5.0,
      flowing: hasMakeupFlow,
    );
    _drawPipe(
      canvas,
      size,
      TwinPipeKind.returnPipe,
      isDark ? const Color(0xFF0A84FF) : const Color(0xFF2563EB),
      width: 7.5,
      flowing: hasAnyFlow,
    );

    for (final boiler in latest.boilers) {
      final norm = pins[boiler.nodeKey];
      if (norm == null) continue;
      _drawBoilerUnit(canvas, size, boiler, _pt(norm, size));
    }

    for (final pump in [...latest.networkPumps, if (latest.makeupPump != null) latest.makeupPump!]) {
      final norm = pins[pump.nodeKey];
      if (norm == null) continue;
      _drawPumpBody(canvas, size, pump, _pt(norm, size));
    }
  }

  void _drawChimney(Canvas canvas, Offset base, Size s) {
    final w = (s.width * 0.032).clamp(12.0, 22.0);
    final h = (s.height * 0.11).clamp(24.0, 48.0);
    final rect = Rect.fromLTWH(base.dx - w / 2, base.dy - h, w, h);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(3)),
      Paint()
        ..shader = LinearGradient(
          colors: isDark
              ? const [Color(0xFF475569), Color(0xFF94A3B8), Color(0xFF334155)]
              : const [Color(0xFFCBD5E1), Color(0xFFF8FAFC), Color(0xFF94A3B8)],
        ).createShader(rect),
    );
    canvas.drawRect(
      Rect.fromLTWH(base.dx - w / 2, base.dy - h * 0.78, w, h * 0.18),
      Paint()..color = const Color(0xFFEF4444).withValues(alpha: 0.85),
    );
  }

  void _drawTank(Canvas canvas, Size s) {
    final center = _pt(const Offset(0.80, 0.39), s);
    final w = (s.width * 0.068).clamp(28.0, 56.0);
    final h = (s.height * 0.25).clamp(58.0, 118.0);
    final rect = Rect.fromCenter(center: center, width: w, height: h);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(w * 0.42)),
      Paint()
        ..shader = LinearGradient(
          colors: isDark
              ? const [Color(0xFF334155), Color(0xFF64748B), Color(0xFF1E293B)]
              : const [Color(0xFFCBD5E1), Color(0xFFF8FAFC), Color(0xFF94A3B8)],
        ).createShader(rect),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(w * 0.42)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.14),
    );
  }

  void _drawElectricalCabinet(Canvas canvas, Size s) {
    final center = _pt(const Offset(0.89, 0.56), s);
    final w = (s.width * 0.078).clamp(32.0, 66.0);
    final h = (s.height * 0.20).clamp(48.0, 94.0);
    final rect = Rect.fromCenter(center: center, width: w, height: h);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? const [Color(0xFF28354D), Color(0xFF1A2334)]
              : const [Color(0xFFE2E8F0), Color(0xFFCBD5E1)],
        ).createShader(rect),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = latest.avrOnReserve
            ? const Color(0xFFFF9F0A)
            : (isDark ? Colors.white24 : Colors.black12),
    );
  }

  void _drawPipe(
    Canvas canvas,
    Size size,
    TwinPipeKind kind,
    Color color, {
    required double width,
    required bool flowing,
  }) {
    final groups = pipes[kind];
    if (groups == null || groups.isEmpty) return;
    final isHighlighted = selectedPipe == kind || hoveredPipe == kind;

    for (final normPts in groups) {
      if (normPts.length < 2) continue;
      final pts = normPts.map((p) => _pt(p, size)).toList();

      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (int i = 1; i < pts.length; i++) {
        path.lineTo(pts[i].dx, pts[i].dy);
      }

      if (isHighlighted) {
        canvas.drawPath(
          path,
          Paint()
            ..color = color.withValues(alpha: 0.35)
            ..style = PaintingStyle.stroke
            ..strokeWidth = width + 9
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }

      canvas.drawPath(
        path.shift(const Offset(0, 2)),
        Paint()
          ..color = Colors.black.withValues(alpha: isDark ? 0.35 : 0.14)
          ..style = PaintingStyle.stroke
          ..strokeWidth = width + 1
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

      canvas.drawPath(
        path,
        Paint()
          ..color = flowing ? color : color.withValues(alpha: 0.42)
          ..style = PaintingStyle.stroke
          ..strokeWidth = isHighlighted ? width + 1.8 : width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

      canvas.drawPath(
        path.shift(const Offset(0, -1.3)),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.32)
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * 0.24
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

      if (flowing) {
        final dotPaint = Paint()
          ..color = Colors.white.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * 0.38
          ..strokeCap = StrokeCap.round;

        for (final metric in path.computeMetrics()) {
          final len = metric.length;
          if (len < 10) continue;
          const step = 30.0;
          final offset = (flowPhase * step) % step;
          for (double d = offset; d < len - 6; d += step) {
            final seg = metric.extractPath(d, math.min(len, d + 9));
            canvas.drawPath(seg, dotPaint);
          }
        }
      }
    }
  }

  void _drawBoilerUnit(
    Canvas canvas,
    Size size,
    UnitTelemetryModel boiler,
    Offset center,
  ) {
    final bCount = math.max(1, latest.boilers.length);
    final bw = (size.width * (bCount <= 3 ? 0.13 : 0.095)).clamp(46.0, 96.0);
    final bh = (size.height * 0.25).clamp(58.0, 114.0);
    final rect = Rect.fromCenter(center: center, width: bw, height: bh);
    final isRunning = latest.isOnline && boiler.isRunning;
    final flame = isRunning && latest.gasValveOpen != false && boiler.flameOn == true;
    final isFault = boiler.isFault;

    final supplyY = size.height * 0.20;
    final returnY = size.height * 0.80;
    final gasY = size.height * 0.33;

    canvas.drawLine(
      Offset(center.dx, rect.top),
      Offset(center.dx, supplyY),
      Paint()
        ..color = (isDark ? const Color(0xFFFF453A) : const Color(0xFFEF4444))
            .withValues(alpha: isRunning ? 0.95 : 0.32)
        ..strokeWidth = 5.2
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      Offset(center.dx + bw * 0.18, rect.bottom),
      Offset(center.dx + bw * 0.18, returnY),
      Paint()
        ..color = (isDark ? const Color(0xFF0A84FF) : const Color(0xFF2563EB))
            .withValues(alpha: isRunning ? 0.95 : 0.35)
        ..strokeWidth = 5.0
        ..strokeCap = StrokeCap.round,
    );
    final gasPath = Path()
      ..moveTo(center.dx - bw * 0.32, gasY)
      ..lineTo(center.dx - bw * 0.32, rect.bottom - 10)
      ..lineTo(center.dx, rect.bottom - 10);
    canvas.drawPath(
      gasPath,
      Paint()
        ..color = (isDark ? const Color(0xFFFFB300) : const Color(0xFFF59E0B))
            .withValues(alpha: flame ? 0.95 : 0.32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.0
        ..strokeJoin = StrokeJoin.round,
    );

    if (isFault) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.inflate(7 + pulsePhase * 4), const Radius.circular(18)),
        Paint()
          ..color = const Color(0xFFFF3B30).withValues(alpha: 0.16 + 0.12 * pulsePhase)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      );
    }

    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.shift(const Offset(0, 5)), const Radius.circular(15)),
      Paint()..color = Colors.black.withValues(alpha: isDark ? 0.38 : 0.14),
    );

    final bodyColors = isFault
        ? (isDark
            ? const [Color(0xFF3E2429), Color(0xFF5A2B31), Color(0xFF2A181C)]
            : const [Color(0xFFE2C9CC), Color(0xFFF6E6E8), Color(0xFFD1B1B5)])
        : (isDark
            ? const [Color(0xFF334155), Color(0xFF64748B), Color(0xFF1E293B)]
            : const [Color(0xFFCBD5E1), Color(0xFFF8FAFC), Color(0xFF94A3B8)]);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(15)),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: bodyColors,
        ).createShader(rect),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(15)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = selectedNodeKey == boiler.nodeKey ? 2.2 : 1.1
        ..color = isFault
            ? const Color(0xFFFF453A).withValues(alpha: 0.8)
            : (isDark ? Colors.white24 : Colors.black12),
    );

    final burnerRect = Rect.fromCenter(
      center: Offset(center.dx, rect.bottom - 10),
      width: bw * 0.42,
      height: 15,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(burnerRect, const Radius.circular(5)),
      Paint()
        ..color = flame
            ? const Color(0xFFDC2626)
            : (isDark ? const Color(0xFF475569) : const Color(0xFF64748B)),
    );
    if (flame) {
      canvas.drawCircle(
        Offset(center.dx, rect.bottom - 10),
        3.5 + pulsePhase * 1.5,
        Paint()..color = const Color(0xFFFDE047),
      );
    }
  }

  void _drawPumpBody(
    Canvas canvas,
    Size size,
    UnitTelemetryModel pump,
    Offset center,
  ) {
    final rect = Rect.fromCenter(center: center, width: 42, height: 24);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()
        ..color = isDark
            ? const Color(0xFF1E293B).withValues(alpha: 0.9)
            : Colors.white.withValues(alpha: 0.9),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = pump.isFault
            ? const Color(0xFFFF3B30)
            : (pump.isRunning ? const Color(0xFF14B8A6) : Colors.grey.withValues(alpha: 0.4)),
    );
  }

  @override
  bool shouldRepaint(covariant _BoilerHall25DPainter oldDelegate) =>
      oldDelegate.flowPhase != flowPhase ||
      oldDelegate.pulsePhase != pulsePhase ||
      oldDelegate.latest != latest ||
      oldDelegate.isDark != isDark ||
      oldDelegate.selectedPipe != selectedPipe ||
      oldDelegate.hoveredPipe != hoveredPipe ||
      oldDelegate.selectedNodeKey != selectedNodeKey;
}
