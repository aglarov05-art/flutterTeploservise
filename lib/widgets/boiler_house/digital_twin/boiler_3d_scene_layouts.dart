/// Калиброванные геометрические раскладки фотореалистичных 3D-разрезов котельной
/// (`assets/images/boiler_twin/boiler_room_{1,2,3,4}.webp`, ровно `1344×756`, `16:9`).
///
/// Все координаты нормализованы в `[0..1] × [0..1]` строго под соотношение сторон `16:9`,
/// поэтому пины (`Г`, `1..N`, `Н`, `Н`, `П`, `Э`), подсветка аварийных котлов,
/// тёплое свечение горелок и интерактивные траектории труб (`Подача`, `Обратка`, `Газ`, `Подпитка`)
/// совпадают с 3D-рендером с точностью до пикселя на iPhone, iPad, Web и Desktop.
library;

import 'dart:math' as math;
import 'dart:ui';

import '../../../models/telemetry_models.dart';
import 'twin_node_popover.dart';

/// Геометрия одного котла на 3D-изометрическом разрезе.
class Boiler3DSlot {
  /// Центр барабана котла (точка привязки пина `1..N` и аварийного свечения).
  final Offset drumCenter;

  /// Центр красной газовой горелки спереди (точка мягкого свечения факела).
  final Offset burnerCenter;

  /// Относительный размер эллипса подсветки барабана (ширина, высота в долях полотна).
  final Size glowSize;

  /// Красный вертикальный стояк подачи от верхнего коллектора в котёл.
  final List<Offset> supplyDrop;

  /// Жёлтый спуск газовой рампы в горелку этого котла.
  final List<Offset> gasDrop;

  /// Синий нижний отвод обратки от котла в передний коллектор.
  final List<Offset> returnBranch;

  const Boiler3DSlot({
    required this.drumCenter,
    required this.burnerCenter,
    required this.glowSize,
    required this.supplyDrop,
    required this.gasDrop,
    required this.returnBranch,
  });
}

/// Полная откалиброванная схема одного 3D-варианта (1, 2, 3 или 4 котла).
class Boiler3DSceneLayout {
  /// Точное соотношение сторон всех 3D-ассетов (`1344 / 756 = 16 / 9`).
  static const double aspectRatio = 16 / 9;

  final int variantCount;
  final String assetPath;
  final List<Boiler3DSlot> boilerSlots;

  /// Основные траектории цветных трубопроводов для hit-test, подсветки и анимации потока.
  final Map<TwinPipeKind, List<List<Offset>>> pipePaths;

  const Boiler3DSceneLayout({
    required this.variantCount,
    required this.assetPath,
    required this.boilerSlots,
    required this.pipePaths,
  });

  // ── Единые узлы (идентичны во всех 4 рендерах с точностью до пикселя) ──
  static const Offset gasPin = Offset(0.195, 0.438);
  static const Offset pump1Pin = Offset(0.558, 0.764);
  static const Offset pump2Pin = Offset(0.660, 0.735);
  static const Offset makeupPin = Offset(0.714, 0.640);
  static const Offset electricalPin = Offset(0.795, 0.585);
  static const Offset heatExchangerPin = Offset(0.735, 0.440);
  static const Offset waterTreatmentPin = Offset(0.735, 0.495);

  /// Общие ветки синего обратного коллектора и насосного контура.
  static const List<Offset> _topBlueCollector = [
    Offset(0.175, 0.368),
    Offset(0.656, 0.252),
    Offset(0.736, 0.322),
    Offset(0.736, 0.365),
  ];

  static const List<Offset> _pumpLoopLeft = [
    Offset(0.502, 0.668),
    Offset(0.542, 0.705),
    Offset(0.542, 0.768),
    Offset(0.698, 0.695),
  ];

  static const List<Offset> _pumpLoopRight = [
    Offset(0.616, 0.630),
    Offset(0.662, 0.672),
    Offset(0.662, 0.734),
    Offset(0.858, 0.672),
  ];

  static const List<Offset> _makeupLine = [
    Offset(0.735, 0.575),
    Offset(0.740, 0.624),
    Offset(0.690, 0.652),
  ];

  /// На одном кадре не больше четырёх физических барабанов. Разбивка
  /// сохраняет паспортные номера и привязку датчиков к конкретному котлу.
  static List<List<UnitTelemetryModel>> boilerGroups(List<UnitTelemetryModel> boilers) {
    const capacity = 4;
    return [
      for (var i = 0; i < boilers.length; i += capacity)
        boilers.sublist(i, math.min(i + capacity, boilers.length)),
    ];
  }

  /// В перехлёсте зон выбираем ближайший барабан или горелку.
  int? boilerAt(Offset point) {
    int? hit;
    var best = 1.0;
    for (final (index, slot) in boilerSlots.indexed) {
      final d = point - slot.drumCenter;
      final drum = Offset(d.dx / (slot.glowSize.width * .56),
          d.dy / (slot.glowSize.height * .58)).distanceSquared;
      final burner = (point - slot.burnerCenter).distanceSquared / (.044 * .044);
      final score = math.min(drum, burner);
      if (score <= best) {
        best = score;
        hit = index;
      }
    }
    return hit;
  }

  /// Коллектор и отводы разделены для анимации. Поток идёт к работающим
  /// горелкам и от работающих котлов, не заходит в отключённый агрегат.
  Map<TwinPipeKind, List<List<Offset>>> activePaths(
      List<UnitTelemetryModel> boilers, {required bool online}) {
    if (!online || boilers.isEmpty || boilers.length != boilerSlots.length) return const {};
    final running = [for (final (i, b) in boilers.indexed) if (b.isRunning) boilerSlots[i]];
    final lit = [for (final (i, b) in boilers.indexed)
      if (b.isRunning && b.flameOn == true) boilerSlots[i]];
    final line = pipePaths[TwinPipeKind.returnPipe]![1];
    return {
      if (running.isNotEmpty) ...{
        TwinPipeKind.supply: [
          [running.last.supplyDrop.first, pipePaths[TwinPipeKind.supply]!.first.first],
          for (final slot in running) slot.supplyDrop.reversed.toList(),
        ],
        TwinPipeKind.returnPipe: [
          _topBlueCollector,
          [line[2], line[1]],
          for (final slot in running) slot.returnBranch.reversed.toList(),
          _pumpLoopLeft, _pumpLoopRight,
        ],
      },
      if (lit.isNotEmpty) TwinPipeKind.gas: [
        [pipePaths[TwinPipeKind.gas]!.first.first, lit.last.gasDrop.first],
        for (final slot in lit) slot.gasDrop,
      ],
      TwinPipeKind.makeup: [_makeupLine],
    };
  }

  /// Подбирает оптимальный 3D-разрез под реальное число котлов в паспорте котельной.
  static Boiler3DSceneLayout forBoilerCount(int boilersCount) {
    if (boilersCount <= 1) return _layout1;
    if (boilersCount == 2) return _layout2;
    if (boilersCount == 3) return _layout3;
    return _layout4;
  }

  /// Возвращает нормализованные позиции всех пинов для данного списка агрегатов.
  Map<String, Offset> computePins(
    List<UnitTelemetryModel> units, {
    Map<String, Offset> customPins = const {},
  }) {
    final result = <String, Offset>{};
    final boilers = units.where((u) => u.kind == 'boiler').toList()
      ..sort((a, b) => (a.boilerNumber ?? 0).compareTo(b.boilerNumber ?? 0));
    final netPumps = units.where((u) => u.kind == 'network_pump').toList();

    for (int i = 0; i < boilers.length; i++) {
      final nk = boilers[i].nodeKey;
      if (customPins.containsKey(nk)) {
        result[nk] = customPins[nk]!;
      } else if (i < boilerSlots.length && boilers.length <= boilerSlots.length) {
        result[nk] = boilerSlots[i].drumCenter;
      } else {
        // Если котлов > 4 — равномерно распределяем вдоль изометрической линии котельного ряда
        final t = boilers.length <= 1 ? 0.5 : i / (boilers.length - 1);
        result[nk] = Offset(
          0.305 + (0.632 - 0.305) * t,
          0.574 + (0.464 - 0.574) * t,
        );
      }
    }

    for (int i = 0; i < netPumps.length; i++) {
      final nk = netPumps[i].nodeKey;
      if (customPins.containsKey(nk)) {
        result[nk] = customPins[nk]!;
      } else if (i == 0) {
        result[nk] = pump1Pin;
      } else if (i == 1) {
        result[nk] = pump2Pin;
      } else {
        final extra = (i - 1) * 0.065;
        result[nk] = Offset(
          (pump2Pin.dx + extra).clamp(0.50, 0.84),
          (pump2Pin.dy - extra * 0.25).clamp(0.66, 0.78),
        );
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
          result[u.nodeKey] = gasPin;
          break;
        case 'makeup_pump':
          result[u.nodeKey] = makeupPin;
          break;
        case 'electrical_panel':
          result[u.nodeKey] = electricalPin;
          break;
        case 'heat_exchanger':
          result[u.nodeKey] = heatExchangerPin;
          break;
        case 'water_treatment':
          result[u.nodeKey] = waterTreatmentPin;
          break;
        default:
          result[u.nodeKey] = const Offset(0.50, 0.50);
      }
    }

    return result;
  }

  /// Возвращает геометрию слота котла `index` (для подсветки аварии и пламени горелки).
  Boiler3DSlot slotForBoiler(int index, int totalBoilers) {
    if (totalBoilers <= boilerSlots.length && index < boilerSlots.length) {
      return boilerSlots[index];
    }
    final t = totalBoilers <= 1 ? 0.5 : index / math.max(1, totalBoilers - 1);
    final center = Offset(
      0.305 + (0.632 - 0.305) * t,
      0.574 + (0.464 - 0.574) * t,
    );
    return Boiler3DSlot(
      drumCenter: center,
      burnerCenter: Offset(center.dx + 0.040, center.dy + 0.075),
      glowSize: const Size(0.11, 0.14),
      supplyDrop: [Offset(center.dx, center.dy - 0.18), Offset(center.dx, center.dy - 0.08)],
      gasDrop: [Offset(center.dx - 0.06, center.dy - 0.12), Offset(center.dx + 0.03, center.dy + 0.07)],
      returnBranch: [Offset(center.dx - 0.02, center.dy + 0.06), Offset(center.dx - 0.02, center.dy + 0.14)],
    );
  }

  // ── Вариант 1: Котельная на 1 котёл ──
  static const _layout1 = Boiler3DSceneLayout(
    variantCount: 1,
    assetPath: 'assets/images/boiler_twin/boiler_room_1.webp',
    boilerSlots: [
      Boiler3DSlot(
        drumCenter: Offset(0.476, 0.520),
        burnerCenter: Offset(0.524, 0.602),
        glowSize: Size(0.155, 0.195),
        supplyDrop: [Offset(0.472, 0.336), Offset(0.476, 0.422)],
        gasDrop: [
          Offset(0.400, 0.386),
          Offset(0.402, 0.495),
          Offset(0.476, 0.618),
          Offset(0.514, 0.608),
        ],
        returnBranch: [Offset(0.466, 0.595), Offset(0.466, 0.675)],
      ),
    ],
    pipePaths: {
      TwinPipeKind.supply: [
        [Offset(0.175, 0.405), Offset(0.472, 0.336), Offset(0.476, 0.422)],
      ],
      TwinPipeKind.returnPipe: [
        _topBlueCollector,
        [Offset(0.466, 0.595), Offset(0.466, 0.675), Offset(0.700, 0.600)],
        _pumpLoopLeft,
        _pumpLoopRight,
      ],
      TwinPipeKind.gas: [
        [
          Offset(0.175, 0.438),
          Offset(0.400, 0.386),
          Offset(0.402, 0.495),
          Offset(0.476, 0.618),
          Offset(0.514, 0.608),
        ],
      ],
      TwinPipeKind.makeup: [_makeupLine],
    },
  );

  // ── Вариант 2: Котельная на 2 котла ──
  static const _layout2 = Boiler3DSceneLayout(
    variantCount: 2,
    assetPath: 'assets/images/boiler_twin/boiler_room_2.webp',
    boilerSlots: [
      Boiler3DSlot(
        drumCenter: Offset(0.352, 0.558),
        burnerCenter: Offset(0.398, 0.636),
        glowSize: Size(0.150, 0.190),
        supplyDrop: [Offset(0.348, 0.365), Offset(0.350, 0.452)],
        gasDrop: [
          Offset(0.272, 0.415),
          Offset(0.272, 0.530),
          Offset(0.355, 0.654),
          Offset(0.388, 0.642),
        ],
        returnBranch: [Offset(0.425, 0.606), Offset(0.474, 0.676)],
      ),
      Boiler3DSlot(
        drumCenter: Offset(0.545, 0.495),
        burnerCenter: Offset(0.592, 0.574),
        glowSize: Size(0.145, 0.185),
        supplyDrop: [Offset(0.542, 0.320), Offset(0.545, 0.402)],
        gasDrop: [
          Offset(0.466, 0.370),
          Offset(0.466, 0.475),
          Offset(0.556, 0.590),
          Offset(0.584, 0.580),
        ],
        returnBranch: [Offset(0.620, 0.546), Offset(0.668, 0.612)],
      ),
    ],
    pipePaths: {
      TwinPipeKind.supply: [
        [Offset(0.175, 0.405), Offset(0.542, 0.320), Offset(0.545, 0.402)],
        [Offset(0.348, 0.365), Offset(0.350, 0.452)],
      ],
      TwinPipeKind.returnPipe: [
        _topBlueCollector,
        [Offset(0.425, 0.606), Offset(0.474, 0.676), Offset(0.668, 0.612), Offset(0.620, 0.546)],
        _pumpLoopLeft,
        _pumpLoopRight,
      ],
      TwinPipeKind.gas: [
        [
          Offset(0.175, 0.438),
          Offset(0.466, 0.370),
          Offset(0.466, 0.475),
          Offset(0.556, 0.590),
          Offset(0.584, 0.580),
        ],
        [
          Offset(0.272, 0.415),
          Offset(0.272, 0.530),
          Offset(0.355, 0.654),
          Offset(0.388, 0.642),
        ],
      ],
      TwinPipeKind.makeup: [_makeupLine],
    },
  );

  // ── Вариант 3: Котельная на 3 котла (мастер-сцена) ──
  static const _layout3 = Boiler3DSceneLayout(
    variantCount: 3,
    assetPath: 'assets/images/boiler_twin/boiler_room_3.webp',
    boilerSlots: [
      Boiler3DSlot(
        drumCenter: Offset(0.352, 0.555),
        burnerCenter: Offset(0.398, 0.635),
        glowSize: Size(0.145, 0.185),
        supplyDrop: [Offset(0.348, 0.365), Offset(0.348, 0.452)],
        gasDrop: [
          Offset(0.272, 0.415),
          Offset(0.272, 0.530),
          Offset(0.355, 0.655),
          Offset(0.388, 0.642),
        ],
        returnBranch: [Offset(0.335, 0.625), Offset(0.338, 0.725)],
      ),
      Boiler3DSlot(
        drumCenter: Offset(0.480, 0.515),
        burnerCenter: Offset(0.525, 0.598),
        glowSize: Size(0.140, 0.180),
        supplyDrop: [Offset(0.476, 0.335), Offset(0.476, 0.422)],
        gasDrop: [
          Offset(0.401, 0.384),
          Offset(0.401, 0.500),
          Offset(0.482, 0.618),
          Offset(0.515, 0.606),
        ],
        returnBranch: [Offset(0.466, 0.588), Offset(0.466, 0.678)],
      ),
      Boiler3DSlot(
        drumCenter: Offset(0.595, 0.480),
        burnerCenter: Offset(0.640, 0.562),
        glowSize: Size(0.135, 0.175),
        supplyDrop: [Offset(0.595, 0.306), Offset(0.596, 0.398)],
        gasDrop: [
          Offset(0.538, 0.350),
          Offset(0.538, 0.460),
          Offset(0.604, 0.580),
          Offset(0.632, 0.570),
        ],
        returnBranch: [Offset(0.584, 0.552), Offset(0.584, 0.640)],
      ),
    ],
    pipePaths: {
      TwinPipeKind.supply: [
        [Offset(0.175, 0.405), Offset(0.595, 0.306), Offset(0.596, 0.398)],
        [Offset(0.348, 0.365), Offset(0.348, 0.452)],
        [Offset(0.476, 0.335), Offset(0.476, 0.422)],
      ],
      TwinPipeKind.returnPipe: [
        _topBlueCollector,
        [Offset(0.335, 0.625), Offset(0.338, 0.725), Offset(0.702, 0.600)],
        [Offset(0.466, 0.588), Offset(0.466, 0.678)],
        [Offset(0.584, 0.552), Offset(0.584, 0.640)],
        _pumpLoopLeft,
        _pumpLoopRight,
      ],
      TwinPipeKind.gas: [
        [
          Offset(0.175, 0.438),
          Offset(0.538, 0.350),
          Offset(0.538, 0.460),
          Offset(0.604, 0.580),
          Offset(0.632, 0.570),
        ],
        [
          Offset(0.272, 0.415),
          Offset(0.272, 0.530),
          Offset(0.355, 0.655),
          Offset(0.388, 0.642),
        ],
        [
          Offset(0.401, 0.384),
          Offset(0.401, 0.500),
          Offset(0.482, 0.618),
          Offset(0.515, 0.606),
        ],
      ],
      TwinPipeKind.makeup: [_makeupLine],
    },
  );

  // ── Вариант 4: Котельная на 4+ котлов ──
  static const _layout4 = Boiler3DSceneLayout(
    variantCount: 4,
    assetPath: 'assets/images/boiler_twin/boiler_room_4.webp',
    boilerSlots: [
      Boiler3DSlot(
        drumCenter: Offset(0.318, 0.568),
        burnerCenter: Offset(0.360, 0.645),
        glowSize: Size(0.125, 0.165),
        supplyDrop: [Offset(0.318, 0.372), Offset(0.318, 0.468)],
        gasDrop: [
          Offset(0.250, 0.420),
          Offset(0.250, 0.540),
          Offset(0.325, 0.665),
          Offset(0.352, 0.655),
        ],
        returnBranch: [Offset(0.308, 0.635), Offset(0.308, 0.735)],
      ),
      Boiler3DSlot(
        drumCenter: Offset(0.425, 0.533),
        burnerCenter: Offset(0.465, 0.610),
        glowSize: Size(0.122, 0.160),
        supplyDrop: [Offset(0.422, 0.347), Offset(0.422, 0.440)],
        gasDrop: [
          Offset(0.358, 0.394),
          Offset(0.358, 0.515),
          Offset(0.430, 0.630),
          Offset(0.456, 0.620),
        ],
        returnBranch: [Offset(0.415, 0.600), Offset(0.415, 0.695)],
      ),
      Boiler3DSlot(
        drumCenter: Offset(0.524, 0.500),
        burnerCenter: Offset(0.562, 0.575),
        glowSize: Size(0.118, 0.155),
        supplyDrop: [Offset(0.520, 0.324), Offset(0.520, 0.415)],
        gasDrop: [
          Offset(0.456, 0.370),
          Offset(0.456, 0.488),
          Offset(0.528, 0.598),
          Offset(0.554, 0.588),
        ],
        returnBranch: [Offset(0.512, 0.568), Offset(0.512, 0.660)],
      ),
      Boiler3DSlot(
        drumCenter: Offset(0.616, 0.468),
        burnerCenter: Offset(0.654, 0.548),
        glowSize: Size(0.115, 0.150),
        supplyDrop: [Offset(0.616, 0.300), Offset(0.616, 0.395)],
        gasDrop: [
          Offset(0.550, 0.347),
          Offset(0.550, 0.462),
          Offset(0.620, 0.570),
          Offset(0.645, 0.560),
        ],
        returnBranch: [Offset(0.606, 0.538), Offset(0.606, 0.628)],
      ),
    ],
    pipePaths: {
      TwinPipeKind.supply: [
        [Offset(0.175, 0.405), Offset(0.616, 0.300), Offset(0.616, 0.395)],
        [Offset(0.318, 0.372), Offset(0.318, 0.468)],
        [Offset(0.422, 0.347), Offset(0.422, 0.440)],
        [Offset(0.520, 0.324), Offset(0.520, 0.415)],
      ],
      TwinPipeKind.returnPipe: [
        _topBlueCollector,
        [Offset(0.308, 0.635), Offset(0.308, 0.735), Offset(0.702, 0.600)],
        [Offset(0.415, 0.600), Offset(0.415, 0.695)],
        [Offset(0.512, 0.568), Offset(0.512, 0.660)],
        [Offset(0.606, 0.538), Offset(0.606, 0.628)],
        _pumpLoopLeft,
        _pumpLoopRight,
      ],
      TwinPipeKind.gas: [
        [
          Offset(0.175, 0.438),
          Offset(0.550, 0.347),
          Offset(0.550, 0.462),
          Offset(0.620, 0.570),
          Offset(0.645, 0.560),
        ],
        [
          Offset(0.250, 0.420),
          Offset(0.250, 0.540),
          Offset(0.325, 0.665),
          Offset(0.352, 0.655),
        ],
        [
          Offset(0.358, 0.394),
          Offset(0.358, 0.515),
          Offset(0.430, 0.630),
          Offset(0.456, 0.620),
        ],
        [
          Offset(0.456, 0.370),
          Offset(0.456, 0.488),
          Offset(0.528, 0.598),
          Offset(0.554, 0.588),
        ],
      ],
      TwinPipeKind.makeup: [_makeupLine],
    },
  );
}
