/// Интерактивная 2.5D / 3D технологическая схема котельной («Живая котельная»)
/// в стиле **iOS 27.2.1 Liquid Glass**:
/// - Режим A (`auto_25d`): процедурная 2.5D-сцена котельного зала под реальное число котлов (`1..N`)
///   с цветными трубопроводами (Подача — алый, Обратка — синий, Газ — жёлтый, Подпитка — бирюзовый),
///   анимацией потока по активным трубам, живым пламенем горелок и интерактивными узлами
///   прямо на трубах (`1..N`, `Н`, `Н`, `П`, `Г`, `Э`);
/// - Режим B (`custom_image`): загруженный 3D-рендер котельной с `InteractiveViewer`
///   и наложением тех же живых пинов в координатах `0..1`;
/// - Клик по пину или прямо по трубе открывает стеклянный поповер `IosMapLiquidGlass`;
/// - На активную аварию выводится стеклянный алерт-баннер с рекомендацией и кнопкой «В инцидент».
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../models/telemetry_models.dart';
import '../../../utils/app_theme.dart';
import '../../ios_ui.dart';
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

  @override
  void initState() {
    super.initState();
    _flowCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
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

  BoilerTelemetryEventModel? get _primaryCriticalEvent {
    for (final e in widget.activeEvents) {
      if (e.severity == 'critical') return e;
    }
    return widget.activeEvents.isNotEmpty ? widget.activeEvents.first : null;
  }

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

  /// Вычисляет нормализованные координаты (0..1 × 0..1) для каждого узла схемы
  /// (либо берёт сохранённые из `config.twinLayoutJson` при `custom_image`).
  Map<String, Offset> _computePinPositions(List<UnitTelemetryModel> units) {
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

    final result = <String, Offset>{};
    final boilers = units.where((u) => u.kind == 'boiler').toList()
      ..sort((a, b) => (a.boilerNumber ?? 0).compareTo(b.boilerNumber ?? 0));
    final netPumps = units.where((u) => u.kind == 'network_pump').toList();

    // Котлы 1..N в центральной галерее с лёгким 2.5D-смещением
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
        final y = 0.48 - t * 0.05; // лёгкая изометрическая диагональ
        result[nk] = Offset(x, y);
      }
    }

    // Сетевые насосы Н-1..Н-K прямо на нижней синей обратной магистрали
    for (int i = 0; i < netPumps.length; i++) {
      final nk = netPumps[i].nodeKey;
      if (customPins.containsKey(nk)) {
        result[nk] = customPins[nk]!;
      } else {
        final x = 0.42 + i * 0.13;
        result[nk] = Offset(x.clamp(0.32, 0.68), 0.80);
      }
    }

    // Остальные узлы: Г (газ слева), П (подпитка справа у бака), Э (электрощит справа)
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

  /// Геометрия основных трубопроводов (в нормализованных координатах 0..1) для отрисовки и hit-test.
  Map<TwinPipeKind, List<Offset>> _buildPipePolylines(Map<String, Offset> pins) {
    final boilers = widget.latest.boilers;
    final firstBoilerX = boilers.isNotEmpty
        ? (pins[boilers.first.nodeKey]?.dx ?? 0.28)
        : 0.28;
    final lastBoilerX = boilers.isNotEmpty
        ? (pins[boilers.last.nodeKey]?.dx ?? 0.66)
        : 0.66;

    return {
      // Подающий коллектор (красный — сверху над котлами)
      TwinPipeKind.supply: [
        const Offset(0.06, 0.22),
        Offset(firstBoilerX, 0.22),
        Offset(lastBoilerX, 0.18),
        const Offset(0.86, 0.18),
      ],
      // Обратный коллектор (синий — снизу через сетевые насосы Н)
      TwinPipeKind.returnPipe: [
        const Offset(0.06, 0.80),
        const Offset(0.42, 0.80),
        const Offset(0.55, 0.80),
        const Offset(0.72, 0.78),
        const Offset(0.88, 0.78),
      ],
      // Газовый коллектор (жёлтый — от узла Г слева ко всем горелкам)
      TwinPipeKind.gas: [
        const Offset(0.06, 0.42),
        const Offset(0.16, 0.42),
        Offset(firstBoilerX, 0.35),
        Offset(lastBoilerX, 0.31),
      ],
      // Линия подпитки и ХВО (от бака запаса через насос П в обратку)
      TwinPipeKind.makeup: [
        const Offset(0.80, 0.53),
        const Offset(0.79, 0.68),
        const Offset(0.74, 0.72),
        const Offset(0.67, 0.78),
      ],
    };
  }

  TwinPipeKind? _hitTestPipe(
    Offset localPos,
    Size size,
    Map<TwinPipeKind, List<Offset>> pipes,
  ) {
    const double thresholdPx = 18.0;
    TwinPipeKind? bestPipe;
    double bestDist = thresholdPx;

    for (final entry in pipes.entries) {
      final pts = entry.value;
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
    final pins = _computePinPositions(widget.latest.units);
    final pipes = _buildPipePolylines(pins);
    final useCustomImage = widget.config.twinVisualMode == 'custom_image' &&
        widget.config.customSchematicUrl != null &&
        widget.config.customSchematicUrl!.isNotEmpty;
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
              // Мини-легенда трубопроводов сверху сцены (кликабельна!)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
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
                  ],
                ),
              ),

              // Интерактивное полотно 2.5D / 3D котельной
              AspectRatio(
                aspectRatio: isCompact ? 4 / 3 : 16 / 9.2,
                child: LayoutBuilder(
                  builder: (ctx, constraints) {
                    final size = Size(constraints.maxWidth, constraints.maxHeight);
                    final pinSize = isCompact ? 30.0 : 36.0;

                    return MouseRegion(
                      onHover: (ev) {
                        final pipeHit = _hitTestPipe(ev.localPosition, size, pipes);
                        if (pipeHit != _hoveredPipe) {
                          setState(() => _hoveredPipe = pipeHit);
                        }
                      },
                      onExit: (_) {
                        if (_hoveredPipe != null) setState(() => _hoveredPipe = null);
                      },
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (details) {
                          final pipeHit = _hitTestPipe(details.localPosition, size, pipes);
                          if (pipeHit != null) {
                            _selectPipe(pipeHit);
                          } else {
                            _clearSelection();
                          }
                        },
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // 1. Фон: кастомный 3D-рендер ИЛИ процедурная 2.5D-сцена iOS Liquid Glass
                            if (useCustomImage)
                              Positioned.fill(
                                child: InteractiveViewer(
                                  minScale: 1.0,
                                  maxScale: 4.0,
                                  child: Image.network(
                                    widget.config.customSchematicUrl!,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => _buildVectorHall(
                                      size,
                                      pins,
                                      pipes,
                                      isDark,
                                    ),
                                  ),
                                ),
                              )
                            else
                              Positioned.fill(
                                child: _buildVectorHall(size, pins, pipes, isDark),
                              ),

                            // 2. Интерактивные пины узлов (1..N, Н, П, Г, Э)
                            for (final unit in widget.latest.units)
                              if (pins.containsKey(unit.nodeKey))
                                _buildUnitPin(
                                  context: context,
                                  unit: unit,
                                  normPos: pins[unit.nodeKey]!,
                                  canvasSize: size,
                                  pinSize: pinSize,
                                ),

                            // 3. Hover-тултип узла или трубы (на Desktop/Web)
                            if (!isCompact &&
                                _selectedNodeKey == null &&
                                _selectedPipe == null &&
                                (_hoveredNodeKey != null || _hoveredPipe != null))
                              _buildHoverTooltip(context, size, pins),

                            // 4. Стеклянный баннер активной аварии (на широком экране — слева внизу сцены)
                            if (!isCompact && alertEvent != null && _selectedUnit == null && _selectedPipe == null)
                              Positioned(
                                left: 14,
                                bottom: 14,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: (size.width * 0.44).clamp(280.0, 410.0),
                                  ),
                                  child: _TwinAlertGlassBanner(
                                    event: alertEvent,
                                    onAction: widget.onCreateOrOpenIncident == null
                                        ? null
                                        : () => widget.onCreateOrOpenIncident!(alertEvent),
                                  ),
                                ),
                              ),

                            // 5. Плавающий поповер узла или трубы на широком экране
                            if (!isCompact && _selectedUnit != null)
                              Positioned(
                                left: _popoverLeft(pins[_selectedUnit!.nodeKey], size.width),
                                top: 14,
                                child: TwinNodePopoverCard(
                                  unit: _selectedUnit!,
                                  onClose: _clearSelection,
                                  onShowTrend: widget.onShowTrend == null
                                      ? null
                                      : () => widget.onShowTrend!(
                                            _selectedUnit!.nodeKey,
                                            _selectedUnit!.label,
                                          ),
                                  onOpenPassport: (_selectedUnit!.equipmentUnitId != null &&
                                          widget.onOpenUnitPassport != null)
                                      ? () => widget.onOpenUnitPassport!(_selectedUnit!)
                                      : null,
                                ),
                              )
                            else if (!isCompact && _selectedPipe != null)
                              Positioned(
                                left: (size.width - 360) / 2,
                                top: 16,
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
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),

              // Короткая подсказка взаимодействия внизу полотна
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 5, 12, 9),
                child: Text(
                  'Нажмите на котёл (1–${math.max(1, widget.latest.boilers.length)}), насосы (Н, П), ГРУ (Г), щит (Э) или на саму трубу',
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

        // На узком смартфоне (< 640 px) поповер и алерт рендерятся строго ПОД схемой без перекрытия пинов!
        if (isCompact && _selectedUnit != null) ...[
          const SizedBox(height: 10),
          Center(
            child: TwinNodePopoverCard(
              unit: _selectedUnit!,
              onClose: _clearSelection,
              onShowTrend: widget.onShowTrend == null
                  ? null
                  : () => widget.onShowTrend!(_selectedUnit!.nodeKey, _selectedUnit!.label),
              onOpenPassport: (_selectedUnit!.equipmentUnitId != null &&
                      widget.onOpenUnitPassport != null)
                  ? () => widget.onOpenUnitPassport!(_selectedUnit!)
                  : null,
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

        if (isCompact && alertEvent != null) ...[
          const SizedBox(height: 10),
          _TwinAlertGlassBanner(
            event: alertEvent,
            onAction: widget.onCreateOrOpenIncident == null
                ? null
                : () => widget.onCreateOrOpenIncident!(alertEvent),
          ),
        ],
      ],
    );
  }

  double _popoverLeft(Offset? pinNorm, double canvasWidth) {
    if (pinNorm == null) return 14;
    // Если пин в правой половине — открываем поповер слева; если слева — справа
    if (pinNorm.dx >= 0.5) {
      return 14;
    }
    return (canvasWidth - 374).clamp(14.0, canvasWidth);
  }

  Widget _buildVectorHall(
    Size size,
    Map<String, Offset> pins,
    Map<TwinPipeKind, List<Offset>> pipes,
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
  }) {
    final brightness = Theme.of(context).brightness;
    final isSelected = _selectedNodeKey == unit.nodeKey;
    final isHovered = _hoveredNodeKey == unit.nodeKey;
    final pinColor = TelemetryFormat.statusColor(
      unit.isFault ? 'critical' : (unit.isWarning ? 'warning' : unit.state),
      brightness,
    );
    final cx = normPos.dx * canvasSize.width;
    final cy = normPos.dy * canvasSize.height;
    final ringSize = pinSize + 18;

    return Positioned(
      left: (cx - ringSize / 2).clamp(0.0, canvasSize.width - ringSize),
      top: (cy - ringSize / 2).clamp(0.0, canvasSize.height - ringSize),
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
              final shouldPulse = unit.isFault || unit.isWarning || isSelected;
              final scale = shouldPulse
                  ? (0.86 + 0.24 * _pulseCtrl.value)
                  : (0.94 + 0.08 * _pulseCtrl.value);
              return Stack(
                alignment: Alignment.center,
                children: [
                  Transform.scale(
                    scale: scale,
                    child: Container(
                      width: ringSize,
                      height: ringSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: pinColor.withValues(
                          alpha: unit.isFault ? 0.22 : (isSelected ? 0.18 : 0.10),
                        ),
                        border: Border.all(
                          color: pinColor.withValues(
                            alpha: unit.isFault ? 0.55 : 0.28,
                          ),
                          width: unit.isFault ? 1.5 : 1.0,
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
              scale: (isSelected || isHovered) ? 1.12 : 1.0,
              child: Container(
                width: pinSize,
                height: pinSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: pinColor,
                  border: Border.all(
                    color: Colors.white,
                    width: isSelected ? 2.6 : 1.8,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: pinColor.withValues(alpha: 0.45),
                      blurRadius: isSelected ? 12 : 7,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Text(
                  unit.badge,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: pinSize * 0.41,
                    fontWeight: FontWeight.w800,
                    height: 1.0,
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
          text = u.label;
          final p = pins[u.nodeKey];
          if (p != null) {
            anchor = Offset(p.dx * canvasSize.width, p.dy * canvasSize.height - 34);
          }
          break;
        }
      }
    } else if (_hoveredPipe != null) {
      text = _hoveredPipe!.title;
      anchor = Offset(canvasSize.width * 0.5, 22);
    }
    if (text == null || anchor == null) return const SizedBox.shrink();

    return Positioned(
      left: (anchor.dx - 90).clamp(10.0, canvasSize.width - 190),
      top: anchor.dy.clamp(8.0, canvasSize.height - 38),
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
              Text(
                value != null ? '$label $value' : label,
                style: TextStyle(
                  fontSize: 11.2,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected ? (isDark ? Colors.white : color) : onSurface.withValues(alpha: 0.85),
                  fontFeatures: const [FontFeature.tabularFigures()],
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
  final VoidCallback? onAction;

  const _TwinAlertGlassBanner({
    required this.event,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final isCrit = event.severity == 'critical';
    final color = isCrit ? AppTheme.red(context) : AppTheme.orange(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return IosMapLiquidGlass(
      key: ValueKey('twin_alert_banner_${event.id}'),
      borderRadius: BorderRadius.circular(18),
      solidColor: color.withValues(alpha: isDark ? 0.86 : 0.90),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isCrit ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
                  size: 18,
                  color: Colors.white,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    event.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.15,
                    ),
                  ),
                ),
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
                  fontSize: 11.8,
                  height: 1.3,
                ),
              ),
            ],
            if (event.recommendation != null && event.recommendation!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Text(
                  'Рекомендация: ${event.recommendation}',
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
              ),
            ],
            if (onAction != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Material(
                  color: Colors.white.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: onAction,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            event.linkedIncidentId != null
                                ? Icons.open_in_new_rounded
                                : Icons.add_alert_rounded,
                            size: 14,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            event.linkedIncidentId != null
                                ? 'Инцидент #${event.linkedIncidentId}'
                                : 'Создать инцидент',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11.8,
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
    );
  }
}

/// Процедурный 2.5D-рендер котельного зала, барабанов котлов 1..N, горелок с живым факелом,
/// дымовых труб, бака ХВО, насосных агрегатов (Н, П), ГРУ (Г), шкафа ГРЩ (Э) и цветных коллекторов с потоком.
class _BoilerHall25DPainter extends CustomPainter {
  final BoilerTelemetryLatestModel latest;
  final Map<String, Offset> pins;
  final Map<TwinPipeKind, List<Offset>> pipes;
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
    // 1. Фон и архитектурный 2.5D-зал котельной
    final bgGrad = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: isDark
          ? const [Color(0xFF101829), Color(0xFF162137)]
          : const [Color(0xFFF3F6FC), Color(0xFFE9EFF8)],
    );
    canvas.drawRect(Offset.zero & size, Paint()..shader = bgGrad.createShader(Offset.zero & size));

    // Лёгкая изометрическая архитектурная сетка пола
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

    // Тонкая инженерная сетка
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

    // 2. Дымовые трубы над крышей (справа и слева)
    _drawChimney(canvas, Offset(size.width * 0.24, size.height * 0.14), size);
    _drawChimney(canvas, Offset(size.width * 0.62, size.height * 0.14), size);

    // 3. Деаэратор / бак запаса воды ХВО справа
    _drawTank(canvas, size);

    // 4. Электрощит ГРЩ-0,4 кВ у правой стены (под пином Э)
    _drawElectricalCabinet(canvas, size);

    // 5. Основные коллекторы трубопроводов + анимация потока
    final hasAnyFlow = (latest.supplyFlowTH ?? 1.0) > 0.1 &&
        latest.boilers.any((b) => b.isRunning);
    final hasGasFlow = latest.gasValveOpen != false &&
        latest.boilers.any((b) => b.flameOn == true);
    final hasMakeupFlow = (latest.makeupFlowTH ?? 0.0) > 0.3;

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

    // 6. Котлы 1..N (корпус барабана, отводы к коллекторам подачи/обратки/газа, горелка + факел)
    for (final boiler in latest.boilers) {
      final norm = pins[boiler.nodeKey];
      if (norm == null) continue;
      _drawBoilerUnit(canvas, size, boiler, _pt(norm, size));
    }

    // 7. Корпуса сетевых и подпиточного насосов прямо на трубах (Н, П)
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
    // Красная маркировочная полоса на дымовой трубе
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
    final normPts = pipes[kind];
    if (normPts == null || normPts.length < 2) return;
    final pts = normPts.map((p) => _pt(p, size)).toList();
    final isHighlighted = selectedPipe == kind || hoveredPipe == kind;

    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (int i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }

    // Мягкое свечение при выборе или наведении на трубу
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

    // Тень под трубой
    canvas.drawPath(
      path.shift(const Offset(0, 2)),
      Paint()
        ..color = Colors.black.withValues(alpha: isDark ? 0.35 : 0.14)
        ..style = PaintingStyle.stroke
        ..strokeWidth = width + 1
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // Основной корпус трубы
    canvas.drawPath(
      path,
      Paint()
        ..color = flowing ? color : color.withValues(alpha: 0.42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isHighlighted ? width + 1.8 : width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // Стеклянный блик сверху трубы
    canvas.drawPath(
      path.shift(const Offset(0, -1.3)),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = width * 0.24
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // Анимация бегущего потока вдоль трубы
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
    final isRunning = boiler.isRunning;
    final isFault = boiler.isFault;

    // Вертикальные отводы от котла к Подаче (сверху), Газу (слева) и Обратке (снизу)
    final supplyY = size.height * 0.20;
    final returnY = size.height * 0.80;
    final gasY = size.height * 0.33;

    // Красный отвод подачи вверх
    canvas.drawLine(
      Offset(center.dx, rect.top),
      Offset(center.dx, supplyY),
      Paint()
        ..color = (isDark ? const Color(0xFFFF453A) : const Color(0xFFEF4444))
            .withValues(alpha: isRunning ? 0.95 : 0.32)
        ..strokeWidth = 5.2
        ..strokeCap = StrokeCap.round,
    );
    // Синий подвод обратки снизу
    canvas.drawLine(
      Offset(center.dx + bw * 0.18, rect.bottom),
      Offset(center.dx + bw * 0.18, returnY),
      Paint()
        ..color = (isDark ? const Color(0xFF0A84FF) : const Color(0xFF2563EB))
            .withValues(alpha: isRunning ? 0.95 : 0.35)
        ..strokeWidth = 5.0
        ..strokeCap = StrokeCap.round,
    );
    // Жёлтый подвод газа к горелке
    final gasPath = Path()
      ..moveTo(center.dx - bw * 0.32, gasY)
      ..lineTo(center.dx - bw * 0.32, rect.bottom - 10)
      ..lineTo(center.dx, rect.bottom - 10);
    canvas.drawPath(
      gasPath,
      Paint()
        ..color = (isDark ? const Color(0xFFFFB300) : const Color(0xFFF59E0B))
            .withValues(alpha: boiler.flameOn == true ? 0.95 : 0.32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.0
        ..strokeJoin = StrokeJoin.round,
    );

    // Аварийное мягкое красное свечение вокруг остановленного котла
    if (isFault) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.inflate(7 + pulsePhase * 4), const Radius.circular(18)),
        Paint()
          ..color = const Color(0xFFFF3B30).withValues(alpha: 0.16 + 0.12 * pulsePhase)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      );
    }

    // Тень подиума котла
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.shift(const Offset(0, 5)), const Radius.circular(15)),
      Paint()..color = Colors.black.withValues(alpha: isDark ? 0.38 : 0.14),
    );

    // Объёмный металлический цилиндр котла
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

    // Горелка на фронте котла + живой огонёк факела
    final burnerRect = Rect.fromCenter(
      center: Offset(center.dx, rect.bottom - 10),
      width: bw * 0.42,
      height: 15,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(burnerRect, const Radius.circular(5)),
      Paint()
        ..color = boiler.flameOn == true
            ? const Color(0xFFDC2626)
            : (isDark ? const Color(0xFF475569) : const Color(0xFF64748B)),
    );
    if (boiler.flameOn == true) {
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
