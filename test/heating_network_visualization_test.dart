import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_legend_pill.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';

PipeSegmentModel _seg({
  String uuid = 'seg-1',
  int? dn = 150,
  PipeMaterial? material = PipeMaterial.steelWelded,
  InsulationType? insulation = InsulationType.ppuPe,
  LayingMethod laying = LayingMethod.channelless,
  int? installYear,
  int? wearPercent,
  SegmentCondition? condition,
  bool isDraft = false,
  String startUuid = 'n1',
  String endUuid = 'n2',
}) {
  return PipeSegmentModel(
    localUuid: uuid,
    startNodeLocalUuid: startUuid,
    endNodeLocalUuid: endUuid,
    coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
    calculatedLengthM: 111.2,
    dnSupplyMm: dn,
    material: material,
    insulationType: insulation,
    layingMethod: laying,
    installYear: installYear,
    wearPercent: wearPercent,
    conditionStatus: condition,
    isDraft: isDraft,
  );
}

void main() {
  group('Phase 4: ГИС-визуализация теплотрасс без красного и hit-testing 26 pt', () {
    test('ГАРД ПАЛИТРЫ: ни один штатный цвет не попадает в красный/красно-оранжевый спектр', () {
      for (final color in HeatingNetworkPalette.allNormalPaletteColors) {
        final hsl = HSLColor.fromColor(color);
        if (hsl.saturation < 0.20) continue; // нейтральные серые (графит/черновик)
        final isRedOrRedOrange = hsl.hue < 25.0 || hsl.hue > 340.0;
        expect(
          isRedOrRedOrange,
          isFalse,
          reason: 'Цвет $color (hue=${hsl.hue.toStringAsFixed(1)}°) нарушает запрет на красный в штатных режимах!',
        );
      }
    });

    test('8 цветов режима «Материал и изоляция» соответствуют спецификации', () {
      expect(
        resolveNormalPipeColor(_seg(insulation: InsulationType.ppuPe), NetworkColorMode.material),
        const Color(0xFF1D6FE2),
      );
      expect(
        resolveNormalPipeColor(_seg(insulation: InsulationType.ppuOc), NetworkColorMode.material),
        const Color(0xFF0891B2),
      );
      expect(
        resolveNormalPipeColor(_seg(insulation: InsulationType.ppm), NetworkColorMode.material),
        const Color(0xFF0D9488),
      );
      expect(
        resolveNormalPipeColor(
          _seg(insulation: InsulationType.mineralWool),
          NetworkColorMode.material,
        ),
        const Color(0xFFB48400),
      );
      expect(
        resolveNormalPipeColor(
          _seg(material: PipeMaterial.pexFlex, insulation: InsulationType.ppuPe),
          NetworkColorMode.material,
        ),
        const Color(0xFF7C3AED),
      );
      expect(
        resolveNormalPipeColor(
          _seg(material: PipeMaterial.stainlessCorrugated, insulation: InsulationType.none),
          NetworkColorMode.material,
        ),
        const Color(0xFF4F46E5),
      );
      expect(
        resolveNormalPipeColor(
          _seg(material: PipeMaterial.steelWelded, insulation: InsulationType.none),
          NetworkColorMode.material,
        ),
        const Color(0xFF475569),
      );
      expect(
        resolveNormalPipeColor(_seg(isDraft: true), NetworkColorMode.material),
        const Color(0xFF94A3B8),
      );
    });

    test('3-канальное кодирование: толщина Ду, паттерны прокладки и подсветка выделения', () {
      expect(strokeWidthForDn(300), 6.5);
      expect(strokeWidthForDn(200), 5.0);
      expect(strokeWidthForDn(100), 3.5);
      expect(strokeWidthForDn(50), 2.5);

      // Канальная прокладка -> двойная линия с тёмной обводкой
      final channelStyle = resolvePipeStyle(
        _seg(dn: 150, laying: LayingMethod.channel),
        mode: NetworkColorMode.material,
      );
      expect(channelStyle.borderStrokeWidth, greaterThan(0));
      expect(channelStyle.borderColor, HeatingNetworkPalette.channelBorder);

      // Надземная и подвал -> разные пунктиры
      final aboveStyle = resolvePipeStyle(
        _seg(laying: LayingMethod.aboveground),
        mode: NetworkColorMode.material,
      );
      final basementStyle = resolvePipeStyle(
        _seg(laying: LayingMethod.basement),
        mode: NetworkColorMode.material,
      );
      expect(aboveStyle.pattern, isNot(const StrokePattern.solid()));
      expect(basementStyle.pattern, isNot(const StrokePattern.solid()));
      expect(aboveStyle.pattern, isNot(equals(basementStyle.pattern)));

      // Выделение: +2 pt и halo-обводка; невыбранные приглушаются до opacity 0.45
      final selectedStyle = resolvePipeStyle(
        _seg(dn: 150),
        mode: NetworkColorMode.material,
        isSelected: true,
        hasAnySelection: true,
        brightness: Brightness.light,
      );
      final dimmedStyle = resolvePipeStyle(
        _seg(dn: 150),
        mode: NetworkColorMode.material,
        isSelected: false,
        hasAnySelection: true,
      );
      expect(selectedStyle.strokeWidth, 7.0); // 5.0 + 2.0
      expect(selectedStyle.selectionHaloColor, HeatingNetworkPalette.selectionGlowLight);
      expect(dimmedStyle.opacity, 0.45);

      // Режим «Возраст / состояние» без красного
      expect(
        resolveNormalPipeColor(_seg(installYear: 2022), NetworkColorMode.conditionAge, currentYear: 2026),
        const Color(0xFF10B981),
      );
      expect(
        resolveNormalPipeColor(_seg(installYear: 2012), NetworkColorMode.conditionAge, currentYear: 2026),
        const Color(0xFF3B82F6),
      );
      expect(
        resolveNormalPipeColor(_seg(installYear: 2001), NetworkColorMode.conditionAge, currentYear: 2026),
        const Color(0xFFD97706),
      );
      expect(
        resolveNormalPipeColor(_seg(installYear: 1985), NetworkColorMode.conditionAge, currentYear: 2026),
        const Color(0xFF9333EA),
      );
    });

    test('hit-testing буфер 26 pt и приоритет узла при наложении ТК + сегмент', () {
      const node = NetworkNodeModel(
        localUuid: 'tk-4',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-4',
        latitude: 0,
        longitude: 0,
      );
      final seg = _seg(uuid: 's1', dn: 150);

      // Простая линейная проекция для детерминированной экранной геометрии:
      // (42.9800, 47.5000) -> (100, 100), (42.9810, 47.5000) -> (100, 200), (0, 0) -> (100, 150)
      Offset project(LatLng p) {
        if (p.latitude == 0 && p.longitude == 0) return const Offset(100, 150);
        if (p.latitude == 42.9800) return const Offset(100, 100);
        return const Offset(100, 200);
      }

      // Клик на 24 pt правее линии (в пределах 26 pt) -> попадание в сегмент
      final hitNearLine = hitTestNetworkAtScreenPoint(
        tapScreenPoint: const Offset(124, 120),
        project: project,
        nodes: const [node],
        segments: [seg],
      );
      expect(hitNearLine.length, 1);
      expect(hitNearLine.first.kind, NetworkHitKind.segment);

      // Клик на 30 pt правее линии (вне 26 pt) -> промах
      final miss = hitTestNetworkAtScreenPoint(
        tapScreenPoint: const Offset(130, 120),
        project: project,
        nodes: const [node],
        segments: [seg],
      );
      expect(miss, isEmpty);

      // Клик в точке ТК-4 -> возвращаются и узел (первым!), и сегмент (для меню выбора)
      final both = hitTestNetworkAtScreenPoint(
        tapScreenPoint: const Offset(102, 150),
        project: project,
        nodes: const [node],
        segments: [seg],
      );
      expect(both.length, 2);
      expect(both.first.kind, NetworkHitKind.node);
      expect(both.last.kind, NetworkHitKind.segment);
    });

    test('buildHeatingNetworkPolylines и маркеры узлов (скрытие по зуму, подсветка границ, connectedLocationIds)', () {
      const nTk = NetworkNodeModel(
        localUuid: 'tk1',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-1',
        latitude: 42.9800,
        longitude: 47.5000,
      );
      const nJunction = NetworkNodeModel(
        localUuid: 'j1',
        nodeType: NetworkNodeType.junction,
        name: 'Стык-1',
        latitude: 42.9805,
        longitude: 47.5000,
      );
      const nHouse = NetworkNodeModel(
        localUuid: 'h1',
        nodeType: NetworkNodeType.buildingEntry,
        locationId: 77,
        latitude: 42.9810,
        longitude: 47.5000,
      );

      final seg1 = _seg(uuid: 's1', startUuid: 'tk1', endUuid: 'j1');
      final seg2 = _seg(uuid: 's2', startUuid: 'j1', endUuid: 'h1');

      // На zoom 12 узлы скрыты, если ничего не выделено
      final markersZoom12 = buildHeatingNetworkNodeMarkers(
        nodes: const [nTk, nJunction, nHouse],
        currentZoom: 12.0,
        brightness: Brightness.light,
      );
      expect(markersZoom12, isEmpty);

      // На zoom 14 показаны ТК и ромб-стык (но не ввод в дом без выделения)
      final markersZoom14 = buildHeatingNetworkNodeMarkers(
        nodes: const [nTk, nJunction, nHouse],
        currentZoom: 14.0,
        brightness: Brightness.light,
      );
      expect(markersZoom14.length, 2);

      // При выделении seg2 оба его граничных узла (j1 и h1) показываются даже на zoom 12
      final markersHighlighted = buildHeatingNetworkNodeMarkers(
        nodes: const [nTk, nJunction, nHouse],
        currentZoom: 12.0,
        brightness: Brightness.light,
        highlightedEndpointUuids: const {'j1', 'h1'},
      );
      expect(markersHighlighted.length, 2);

      // Выделенный сегмент добавляет halo-полилинию (+1 к числу полилиний)
      final polys = buildHeatingNetworkPolylines(
        segments: [seg1, seg2],
        colorMode: NetworkColorMode.material,
        brightness: Brightness.light,
        selectedSegmentLocalUuid: 's2',
      );
      expect(polys.length, 3); // s1 + halo(s2) + s2

      // Дом 77 попал в connectedLocationIds -> старый прямой луч скроется
      expect(MapData.computeConnectedLocationIds([nTk, nJunction, nHouse], [seg1, seg2]), {77});
    });

    testWidgets('NetworkLegendPill раскрывает легенду и переключает режим раскраски', (tester) async {
      NetworkColorMode currentMode = NetworkColorMode.material;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return Align(
                  alignment: Alignment.topRight,
                  child: NetworkLegendPill(
                    mode: currentMode,
                    segmentsCount: 3,
                    onModeChanged: (m) => setState(() => currentMode = m),
                  ),
                );
              },
            ),
          ),
        ),
      );

      expect(find.text('Материал'), findsOneWidget);
      await tester.tap(find.text('Материал'));
      await tester.pumpAndSettle();

      expect(find.text('Режим раскраски трасс'), findsOneWidget);
      await tester.tap(find.text('Диаметр'));
      await tester.pumpAndSettle();

      expect(currentMode, NetworkColorMode.diameter);
      expect(find.text('Ду 250 мм и выше (6.5 pt)'), findsOneWidget);
    });
  });
}
