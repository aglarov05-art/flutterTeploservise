/// Трёхканальное ГИС-кодирование тепловых сетей на карте (строго БЕЗ красного
/// в штатных режимах — красный зарезервирован исключительно под аварии/порывы).
///
/// Канал 1 (Цвет)    = режим раскраски (`material` / `diameter` / `conditionAge`).
/// Канал 2 (Толщина) = условный диаметр Ду (`6.5 / 5.0 / 3.5 / 2.5 pt`).
/// Канал 3 (Паттерн) = способ прокладки (сплошная / двойная ж/б канал / длинный / короткий пунктир).
library;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';

import '../models/heating_network_models.dart';

enum NetworkColorMode {
  supplyReturn('Подача / Обратка', Icons.compare_arrows_rounded),
  material('Материал', Icons.layers_rounded),
  diameter('Диаметр', Icons.straighten_rounded),
  conditionAge('Износ / возраст', Icons.schedule_rounded);

  final String title;
  final IconData icon;
  const NetworkColorMode(this.title, this.icon);
}

/// Строго проверенная палитра штатных цветов (ноль красного / красно-оранжевого).
class HeatingNetworkPalette {
  HeatingNetworkPalette._();

  // Режим «Материал и изоляция»
  static const Color steelPpuPe = Color(0xFF1D6FE2);      // Сталь в ППУ-ПЭ (насыщенный синий)
  static const Color steelPpuOc = Color(0xFF0891B2);      // Сталь в ППУ-ОЦ (голубой/циан)
  static const Color steelPpm = Color(0xFF0D9488);        // Сталь в ППМ (бирюзовый)
  static const Color steelMineralWool = Color(0xFFB48400); // Сталь в минвате / старая (охра/оливково-золотой)
  static const Color pexFlex = Color(0xFF7C3AED);         // Полимер PEX Изопрофлекс (фиолетовый)
  static const Color stainlessOrPp = Color(0xFF4F46E5);   // Гофро-нержавейка / ПП (индиго)
  static const Color steelBare = Color(0xFF475569);       // Сталь без изоляции (тёмный графит)
  static const Color draft = Color(0xFF94A3B8);           // Черновик (светло-серый)

  // Режим «По диаметру (Ду)»
  static const Color dnSmall = Color(0xFF2DD4BF);   // Ду <= 65 (мятный)
  static const Color dnMedium = Color(0xFF06B6D4);  // Ду 80-125 (циан)
  static const Color dnLarge = Color(0xFF2563EB);   // Ду 150-200 (тёмно-синий)
  static const Color dnTrunk = Color(0xFF3730A3);   // Ду >= 250 (глубокий индиго)

  // Режим «По возрасту / состоянию» (строго без красного!)
  static const Color ageNew = Color(0xFF10B981);        // До 10 лет / отличное (изумрудный)
  static const Color ageWorking = Color(0xFF3B82F6);    // 10-20 лет / рабочее (синий)
  static const Color ageOld = Color(0xFFD97706);        // 20-30 лет / старое (янтарный)
  static const Color ageDilapidated = Color(0xFF9333EA); // >30 лет / ветхое (пурпурный)

  // Подсветка выделенного сегмента и обводка ж/б канала
  static const Color channelBorder = Color(0xFF0F172A);
  static const Color selectionGlowLight = Color(0xFFFACC15); // Золотой на светлой карте
  static const Color selectionGlowDark = Color(0xFFFFFFFF);  // Белый на тёмной карте

  // Временный ремонт (хомут / латка / времянка ОЗП) — строго янтарно-жёлтый (НЕ красный!)
  static const Color temporaryRepairClamp = Color(0xFFF59E0B);

  // Режим «Подача / Обратка» (параллельные линии как на диспетчерской карте) + 3D-котельные
  static const Color supplyPipe = Color(0xFFEF4444);              // Подача (горячая)
  static const Color returnPipe = Color(0xFF2563EB);              // Обратка (обратный трубопровод)
  static const Color boiler3dNormal = Color(0xFF0E7490);          // 3D-котельная (штатно, бирюза)
  static const Color boiler3dConnectedHouse = Color(0xFF14B8A6);  // Подключённые дома (подсветка сети)

  // Зарезервированы ИСКЛЮЧИТЕЛЬНО под активные инциденты / порывы (Фаза 6)
  static const Color emergencyFull = Color(0xFFDC2626);
  static const Color emergencyPartial = Color(0xFFEA580C);

  /// Все штатные цвета (для автоматического теста-гарда отсутствия красного).
  static const List<Color> allNormalPaletteColors = [
    steelPpuPe,
    steelPpuOc,
    steelPpm,
    steelMineralWool,
    pexFlex,
    stainlessOrPp,
    steelBare,
    draft,
    dnSmall,
    dnMedium,
    dnLarge,
    dnTrunk,
    ageNew,
    ageWorking,
    ageOld,
    ageDilapidated,
  ];
}

class LegendSwatch {
  final Color color;
  final String label;
  final bool isDashed;
  const LegendSwatch(this.color, this.label, {this.isDashed = false});
}

class PipeVisualStyle {
  final Color color;
  final double strokeWidth;
  final StrokePattern pattern;
  final double borderStrokeWidth;
  final Color borderColor;
  final Color? selectionHaloColor;
  final double selectionHaloWidth;
  final double opacity;

  const PipeVisualStyle({
    required this.color,
    required this.strokeWidth,
    required this.pattern,
    this.borderStrokeWidth = 0.0,
    this.borderColor = Colors.transparent,
    this.selectionHaloColor,
    this.selectionHaloWidth = 0.0,
    this.opacity = 1.0,
  });
}

/// Толщина линии по условному диаметру Ду (мм).
double strokeWidthForDn(int? dnMm) {
  if (dnMm == null || dnMm <= 65) return 2.5;
  if (dnMm <= 125) return 3.5;
  if (dnMm <= 200) return 5.0;
  return 6.5;
}

/// Паттерн линии по способу прокладки (плюс обводка для ж/б канала).
({StrokePattern pattern, double borderWidth, Color borderColor}) patternForLayingMethod(
  LayingMethod method, {
  bool isDraft = false,
}) {
  if (isDraft) {
    return (
      pattern: StrokePattern.dashed(segments: const [8, 6]),
      borderWidth: 0.0,
      borderColor: Colors.transparent,
    );
  }
  return switch (method) {
    LayingMethod.channelless => (
        pattern: const StrokePattern.solid(),
        borderWidth: 0.0,
        borderColor: Colors.transparent,
      ),
    LayingMethod.channel || LayingMethod.tunnel => (
        pattern: const StrokePattern.solid(),
        borderWidth: 2.2,
        borderColor: HeatingNetworkPalette.channelBorder,
      ),
    LayingMethod.aboveground => (
        pattern: StrokePattern.dashed(segments: const [14, 7]),
        borderWidth: 0.0,
        borderColor: Colors.transparent,
      ),
    LayingMethod.basement => (
        pattern: StrokePattern.dashed(segments: const [5, 5]),
        borderWidth: 0.0,
        borderColor: Colors.transparent,
      ),
  };
}

/// Базовый цвет сегмента в выбранном режиме раскраски (строго БЕЗ красного).
Color resolveNormalPipeColor(
  PipeSegmentModel seg,
  NetworkColorMode mode, {
  int? currentYear,
}) {
  if (seg.isDraft) return HeatingNetworkPalette.draft;

  switch (mode) {
    case NetworkColorMode.supplyReturn:
      // Базовый цвет одиночного стиля (строго не красный); параллельная пара «Подача + Обратка»
      // строится явно в `buildHeatingNetworkPolylines`.
      return HeatingNetworkPalette.returnPipe;

    case NetworkColorMode.material:
      if (seg.material == PipeMaterial.pexFlex) {
        return HeatingNetworkPalette.pexFlex;
      }
      if (seg.material == PipeMaterial.stainlessCorrugated || seg.material == PipeMaterial.pp) {
        return HeatingNetworkPalette.stainlessOrPp;
      }
      return switch (seg.insulationType) {
        InsulationType.ppuPe => HeatingNetworkPalette.steelPpuPe,
        InsulationType.ppuOc => HeatingNetworkPalette.steelPpuOc,
        InsulationType.ppm => HeatingNetworkPalette.steelPpm,
        InsulationType.mineralWool || InsulationType.apb => HeatingNetworkPalette.steelMineralWool,
        InsulationType.none => HeatingNetworkPalette.steelBare,
        null => seg.material == null
            ? HeatingNetworkPalette.draft
            : HeatingNetworkPalette.steelPpuPe,
      };

    case NetworkColorMode.diameter:
      final dn = seg.dnSupplyMm;
      if (dn == null) return HeatingNetworkPalette.draft;
      if (dn <= 65) return HeatingNetworkPalette.dnSmall;
      if (dn <= 125) return HeatingNetworkPalette.dnMedium;
      if (dn <= 200) return HeatingNetworkPalette.dnLarge;
      return HeatingNetworkPalette.dnTrunk;

    case NetworkColorMode.conditionAge:
      // Сначала смотрим явное техническое состояние / процент износа, затем возраст
      if (seg.conditionStatus == SegmentCondition.preEmergency ||
          seg.conditionStatus == SegmentCondition.dilapidated ||
          (seg.wearPercent != null && seg.wearPercent! >= 75)) {
        return HeatingNetworkPalette.ageDilapidated;
      }
      if (seg.wearPercent != null) {
        if (seg.wearPercent! < 25) return HeatingNetworkPalette.ageNew;
        if (seg.wearPercent! < 50) return HeatingNetworkPalette.ageWorking;
        return HeatingNetworkPalette.ageOld;
      }
      final age = seg.ageYears(currentYear);
      if (age != null) {
        if (age < 10) return HeatingNetworkPalette.ageNew;
        if (age < 20) return HeatingNetworkPalette.ageWorking;
        if (age < 30) return HeatingNetworkPalette.ageOld;
        return HeatingNetworkPalette.ageDilapidated;
      }
      return switch (seg.conditionStatus) {
        SegmentCondition.excellent => HeatingNetworkPalette.ageNew,
        SegmentCondition.satisfactory => HeatingNetworkPalette.ageWorking,
        SegmentCondition.dilapidated || SegmentCondition.preEmergency =>
          HeatingNetworkPalette.ageDilapidated,
        null => HeatingNetworkPalette.draft,
      };
  }
}

/// Повышает яркость и насыщенность штатного цвета для hover-подсветки мышкой
/// (сохраняет исходный тон — гарантированно НЕ смещает цвет в красный спектр).
Color brightenPipeColorForHover(Color baseColor) {
  final hsl = HSLColor.fromColor(baseColor);
  final nextLightness = (hsl.lightness + 0.11).clamp(0.0, 0.82);
  final nextSaturation = hsl.saturation > 0.08
      ? (hsl.saturation + 0.10).clamp(0.0, 1.0)
      : hsl.saturation;
  return hsl.withLightness(nextLightness).withSaturation(nextSaturation).toColor();
}

/// Полный расчёт визуального стиля участка теплотрассы с учётом выделения, hover и аварии.
PipeVisualStyle resolvePipeStyle(
  PipeSegmentModel seg, {
  required NetworkColorMode mode,
  bool isSelected = false,
  bool hasAnySelection = false,
  bool isHovered = false,
  bool hasAnyHover = false,
  bool isEmergency = false,
  String emergencySeverity = 'full',
  Brightness brightness = Brightness.light,
  int? currentYear,
}) {
  final rawColor = isEmergency
      ? (emergencySeverity == 'partial'
          ? HeatingNetworkPalette.emergencyPartial
          : HeatingNetworkPalette.emergencyFull)
      : resolveNormalPipeColor(seg, mode, currentYear: currentYear);

  final effectiveHover = isHovered && !isSelected;
  final baseColor = (effectiveHover && !isEmergency)
      ? brightenPipeColorForHover(rawColor)
      : rawColor;

  final baseWidth = strokeWidthForDn(seg.dnSupplyMm);
  final laying = patternForLayingMethod(seg.layingMethod, isDraft: seg.isDraft && !isEmergency);

  final double opacity;
  if (hasAnySelection && !isSelected && !isEmergency) {
    opacity = isHovered ? 0.85 : 0.45;
  } else if (!hasAnySelection && hasAnyHover && !isHovered && !isEmergency) {
    opacity = 0.72;
  } else {
    opacity = 1.0;
  }

  final double width;
  if (isSelected) {
    width = baseWidth + 2.0;
  } else if (effectiveHover) {
    width = baseWidth + 2.5;
  } else if (isEmergency) {
    width = baseWidth + 1.5;
  } else {
    width = baseWidth;
  }

  final Color? haloColor;
  final double haloWidth;
  if (isSelected) {
    haloColor = brightness == Brightness.dark
        ? HeatingNetworkPalette.selectionGlowDark
        : HeatingNetworkPalette.selectionGlowLight;
    haloWidth = width + 6.0;
  } else if (effectiveHover) {
    // Яркое контрастное свечение вокруг собственного (не красного) цвета при наведении мышкой
    haloColor = baseColor.withValues(alpha: brightness == Brightness.dark ? 0.55 : 0.42);
    haloWidth = width + 7.5;
  } else {
    haloColor = null;
    haloWidth = 0.0;
  }

  return PipeVisualStyle(
    color: baseColor.withValues(alpha: opacity),
    strokeWidth: width,
    pattern: laying.pattern,
    borderStrokeWidth: laying.borderWidth,
    borderColor: laying.borderWidth > 0
        ? laying.borderColor.withValues(alpha: opacity)
        : Colors.transparent,
    selectionHaloColor: haloColor,
    selectionHaloWidth: haloWidth,
    opacity: opacity,
  );
}

/// Справочник элементов легенды для текущего режима раскраски.
List<LegendSwatch> legendSwatchesForMode(NetworkColorMode mode) {
  return switch (mode) {
    NetworkColorMode.supplyReturn => const [
        LegendSwatch(HeatingNetworkPalette.supplyPipe, 'Подача (прямая труба)'),
        LegendSwatch(HeatingNetworkPalette.returnPipe, 'Обратка (обратная труба)'),
        LegendSwatch(HeatingNetworkPalette.boiler3dNormal, 'Котельные (3D-здания)'),
        LegendSwatch(HeatingNetworkPalette.boiler3dConnectedHouse, 'Подключённые дома'),
      ],
    NetworkColorMode.material => const [
        LegendSwatch(HeatingNetworkPalette.steelPpuPe, 'Сталь в ППУ-ПЭ (подземная)'),
        LegendSwatch(HeatingNetworkPalette.steelPpuOc, 'Сталь в ППУ-ОЦ (оцинковка)'),
        LegendSwatch(HeatingNetworkPalette.steelPpm, 'Сталь в ППМ-изоляции'),
        LegendSwatch(HeatingNetworkPalette.steelMineralWool, 'Сталь в минвате / старая'),
        LegendSwatch(HeatingNetworkPalette.pexFlex, 'Полимер PEX (Изопрофлекс)'),
        LegendSwatch(HeatingNetworkPalette.stainlessOrPp, 'Гофро-нержавейка / ПП'),
        LegendSwatch(HeatingNetworkPalette.steelBare, 'Сталь без изоляции'),
        LegendSwatch(HeatingNetworkPalette.draft, 'Черновик (паспорт пуст)', isDashed: true),
      ],
    NetworkColorMode.diameter => const [
        LegendSwatch(HeatingNetworkPalette.dnTrunk, 'Ду 250 мм и выше (6.5 pt)'),
        LegendSwatch(HeatingNetworkPalette.dnLarge, 'Ду 150–200 мм (5.0 pt)'),
        LegendSwatch(HeatingNetworkPalette.dnMedium, 'Ду 80–125 мм (3.5 pt)'),
        LegendSwatch(HeatingNetworkPalette.dnSmall, 'Ду 65 мм и ниже (2.5 pt)'),
      ],
    NetworkColorMode.conditionAge => const [
        LegendSwatch(HeatingNetworkPalette.ageNew, 'Новый (< 10 лет / отличное)'),
        LegendSwatch(HeatingNetworkPalette.ageWorking, 'Рабочий (10–20 лет)'),
        LegendSwatch(HeatingNetworkPalette.ageOld, 'Старый (20–30 лет)'),
        LegendSwatch(HeatingNetworkPalette.ageDilapidated, 'Ветхий (> 30 лет / > 75%)'),
      ],
  };
}
