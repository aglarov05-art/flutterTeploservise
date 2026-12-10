import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/network_editor_controller.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/boiler_house/boiler_house_mini_card.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_editor_overlay.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_legend_pill.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_map_layers.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_mini_card.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_sheet.dart';
import 'package:teploservice_flutter/widgets/heating_network/schematic_line_mini_card.dart';
import 'package:teploservice_flutter/services/server_manager.dart';

bool _isRedHue(Color c) {
  final hsl = HSLColor.fromColor(c);
  if (hsl.saturation < 0.30) return false;
  return hsl.hue <= 16.0 || hsl.hue >= 344.0;
}

void main() {
  group('1. Hover-подсветка участка теплотрассы (жирнее, ярче, строго без красного)', () {
    final segA = PipeSegmentModel(
      localUuid: 'seg-a',
      startNodeLocalUuid: 'n0',
      endNodeLocalUuid: 'n1',
      name: 'Котельная №1 → ТК-1',
      coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
      calculatedLengthM: 111.0,
      dnSupplyMm: 150,
      material: PipeMaterial.steelWelded,
      insulationType: InsulationType.ppuPe,
      layingMethod: LayingMethod.channelless,
      installYear: 2022,
      isDraft: false,
    );

    final segB = PipeSegmentModel(
      localUuid: 'seg-b',
      startNodeLocalUuid: 'n1',
      endNodeLocalUuid: 'n2',
      name: 'ТК-1 → Дом 5',
      coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9820, 47.5000)],
      calculatedLengthM: 111.0,
      dnSupplyMm: 100,
      material: PipeMaterial.steelWelded,
      insulationType: InsulationType.mineralWool,
      layingMethod: LayingMethod.channel,
      installYear: 1989,
      isDraft: false,
    );

    test('resolvePipeStyle: наведённый участок +2.5 pt и ярче, соседние приглушены до 0.72, без красного', () {
      for (final mode in NetworkColorMode.values) {
        final normalA = resolvePipeStyle(
          segA,
          mode: mode,
          brightness: Brightness.light,
        );
        final hoveredA = resolvePipeStyle(
          segA,
          mode: mode,
          brightness: Brightness.light,
          isHovered: true,
          hasAnyHover: true,
        );
        final dimmedB = resolvePipeStyle(
          segB,
          mode: mode,
          brightness: Brightness.light,
          isHovered: false,
          hasAnyHover: true,
        );
        final normalB = resolvePipeStyle(
          segB,
          mode: mode,
          brightness: Brightness.light,
        );

        // Толщина наведённого ровно на +2.5 pt больше базовой
        expect(hoveredA.strokeWidth, closeTo(normalA.strokeWidth + 2.5, 0.01));
        // Яркость выше
        final baseL = HSLColor.fromColor(normalA.color).lightness;
        final hoverL = HSLColor.fromColor(hoveredA.color).lightness;
        expect(hoverL, greaterThan(baseL));
        // Есть контрастное свечение (halo) вокруг наведённого участка
        expect(hoveredA.selectionHaloColor, isNotNull);
        expect(hoveredA.selectionHaloWidth, greaterThan(hoveredA.strokeWidth));
        // Строго без красного цвета в штатном режиме
        expect(_isRedHue(hoveredA.color), isFalse);
        expect(_isRedHue(hoveredA.selectionHaloColor!), isFalse);

        // Соседний невыделенный участок приглушается до ~0.72 и не меняется по толщине
        expect(dimmedB.strokeWidth, closeTo(normalB.strokeWidth, 0.01));
        expect(dimmedB.color.a, closeTo(0.72, 0.03));
        expect(dimmedB.selectionHaloColor, isNull);
      }
    });

    test('buildHeatingNetworkPolylines: подсвечивает только наведённый сегмент и возвращает вид при уходе мыши', () {
      final baseLines = buildHeatingNetworkPolylines(
        segments: [segA, segB],
        colorMode: NetworkColorMode.material,
        brightness: Brightness.light,
      );
      final hoverLines = buildHeatingNetworkPolylines(
        segments: [segA, segB],
        colorMode: NetworkColorMode.material,
        brightness: Brightness.light,
        hoveredSegmentLocalUuid: 'seg-a',
      );

      // При hover добавляется свечение (halo) для seg-a → линий больше
      expect(hoverLines.length, greaterThan(baseLines.length));

      // Максимальная толщина наведённого участка выше базовой, а seg-b остался приглушённым
      final hoverCoreA = hoverLines.last;
      expect(hoverCoreA.points, segA.coordinates);
      expect(hoverCoreA.strokeWidth, closeTo(strokeWidthForDn(150) + 2.5, 0.01));
      expect(_isRedHue(hoverCoreA.color), isFalse);

      // У seg-b прозрачность ~0.72
      final segBLines = hoverLines.where((p) => p.points == segB.coordinates).toList();
      expect(segBLines, isNotEmpty);
      expect(segBLines.last.color.a, closeTo(0.72, 0.03));
    });
  });

  group('2. Двухшаговый клик по участку: квадратик-превью -> полная карточка PipeSegmentSheet', () {
    final testSegment = PipeSegmentModel(
      localUuid: 'seg-ux-1',
      startNodeLocalUuid: 'bh-node-1',
      endNodeLocalUuid: 'tk-node-2',
      name: 'Котельная №1 → ТК-2',
      coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
      calculatedLengthM: 111.0,
      networkRole: NetworkRole.trunk,
      dnSupplyMm: 150,
      material: PipeMaterial.steelWelded,
      insulationType: InsulationType.ppuPe,
      layingMethod: LayingMethod.channelless,
      installYear: 2022,
      conditionStatus: SegmentCondition.excellent,
      isDraft: false,
    );

    testWidgets('клик по участку -> квадратик с краткими свойствами -> клик по квадратику -> PipeSegmentSheet', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      bool continueTriggered = false;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: _SegmentTwoStepHarness(
              segment: testSegment,
              onContinue: () => continueTriggered = true,
            ),
          ),
        ),
      );

      // До клика мини-карточки и полной шторки нет
      expect(find.byKey(const ValueKey('pipe_segment_mini_card_surface')), findsNothing);
      expect(find.byType(PipeSegmentSheet), findsNothing);

      // Шаг 1: клик по участку трассы на карте
      await tester.tap(find.byKey(const ValueKey('fake_pipe_segment_tap_target')));
      await tester.pumpAndSettle();

      // Появился компактный квадратик с ключевыми свойствами участка (а шторка НЕ открылась)
      expect(find.byKey(const ValueKey('pipe_segment_mini_card_surface')), findsOneWidget);
      expect(find.byType(PipeSegmentSheet), findsNothing);
      expect(find.text('Котельная №1 → ТК-2'), findsOneWidget);
      expect(find.text('Ду 150'), findsOneWidget);
      expect(find.textContaining('111 м'), findsOneWidget);
      expect(find.text('Сталь э/с • ППУ-ПЭ'), findsOneWidget);
      expect(find.text('Подробные свойства'), findsOneWidget);

      // Проверяем мини-кнопку «+ Продолжить» (не открывает полную шторку)
      await tester.tap(find.byKey(const ValueKey('pipe_mini_card_continue_btn')));
      await tester.pumpAndSettle();
      expect(continueTriggered, isTrue);
      expect(find.byType(PipeSegmentSheet), findsNothing);

      // Проверяем кнопку закрытия ×
      await tester.tap(find.byKey(const ValueKey('pipe_segment_mini_card_close_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pipe_segment_mini_card_surface')), findsNothing);

      // Повторно кликаем по участку → Шаг 2: кликаем по поверхности квадратика → открывается PipeSegmentSheet
      await tester.tap(find.byKey(const ValueKey('fake_pipe_segment_tap_target')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pipe_segment_mini_card_surface')));
      await tester.pumpAndSettle();

      expect(find.byType(PipeSegmentSheet), findsOneWidget);
      expect(find.text('Диаметр условный — Ду подачи (мм)'), findsOneWidget);
    });
  });

  group('3. Конструктор сетей: directTap, подсказки, Стык (сменить трубу), кольца и врезка тройника', () {
    test('автовыбор режима ввода: directTap для Web/Desktop и centerCrosshair для узкого мобильного', () {
      expect(
        defaultAimModeForPlatform(isWeb: true, platform: TargetPlatform.macOS, screenWidth: 1280),
        AimInputMode.directTap,
      );
      expect(
        defaultAimModeForPlatform(isWeb: false, platform: TargetPlatform.windows, screenWidth: 1440),
        AimInputMode.directTap,
      );
      expect(
        defaultAimModeForPlatform(isWeb: false, platform: TargetPlatform.iOS, screenWidth: 390),
        AimInputMode.centerCrosshair,
      );
      expect(
        defaultAimModeForPlatform(isWeb: false, platform: TargetPlatform.android, screenWidth: 412),
        AimInputMode.centerCrosshair,
      );
      expect(
        defaultAimModeForPlatform(isWeb: false, platform: TargetPlatform.iOS, screenWidth: 1024),
        AimInputMode.directTap,
      );
    });

    test('computeSnapActionHint формирует контекстные подписи магнита для котельной, кольца, тройника и дома', () {
      final bh = BoilerHouseResponse(
        id: 1,
        address: 'Котельная №1',
        latitude: 42.9800,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final loc = SavedLocationResponse(
        id: 55,
        name: 'ул. Мира, 12',
        latitude: 42.9830,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      const n0 = NetworkNodeModel(
        localUuid: 'n0',
        nodeType: NetworkNodeType.boilerHouse,
        name: 'Котельная №1',
        boilerHouseId: 1,
        latitude: 42.9800,
        longitude: 47.5000,
      );
      const n1 = NetworkNodeModel(
        localUuid: 'n1',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-2',
        latitude: 42.9810,
        longitude: 47.5000,
      );
      const nFar = NetworkNodeModel(
        localUuid: 'n-far',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-9',
        latitude: 42.9900,
        longitude: 47.5100,
      );
      final seg01 = PipeSegmentModel(
        localUuid: 's01',
        startNodeLocalUuid: 'n0',
        endNodeLocalUuid: 'n1',
        coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        calculatedLengthM: 111.0,
      );

      // До старта → «Начать от Котельной»
      final startBhHint = computeSnapActionHint(
        snap: SnapTarget(
          kind: SnapTargetKind.boilerHouse,
          point: const LatLng(42.9800, 47.5000),
          distancePx: 3,
          label: bh.address,
          boilerHouse: bh,
        ),
        hasDraftStart: false,
        existingNodes: const [n0, n1, nFar],
        existingSegments: [seg01],
      );
      expect(startBhHint, 'Начать от Котельной');

      // Во время рисования от n0 к узлу n1 той же связной компоненты → «Замкнуть кольцо к ТК-2»
      final ringHint = computeSnapActionHint(
        snap: SnapTarget(
          kind: SnapTargetKind.node,
          point: n1.latLng,
          distancePx: 4,
          label: n1.displayName,
          node: n1,
        ),
        hasDraftStart: true,
        startNode: n0,
        existingNodes: const [n0, n1, nFar],
        existingSegments: [seg01],
      );
      expect(ringHint, 'Замкнуть кольцо к ТК-2');

      // К узлу в другой несвязанной компоненте → «Соединить с ТК-9»
      final connectHint = computeSnapActionHint(
        snap: SnapTarget(
          kind: SnapTargetKind.node,
          point: nFar.latLng,
          distancePx: 4,
          label: nFar.displayName,
          node: nFar,
        ),
        hasDraftStart: true,
        startNode: n0,
        existingNodes: const [n0, n1, nFar],
        existingSegments: [seg01],
      );
      expect(connectHint, 'Соединить с ТК-9');

      // На середину существующего участка → «Врезать тройник / замкнуть кольцо»
      final teeHint = computeSnapActionHint(
        snap: SnapTarget(
          kind: SnapTargetKind.segmentEdge,
          point: const LatLng(42.9805, 47.5000),
          distancePx: 2,
          label: seg01.shortMapLabel,
          segment: seg01,
        ),
        hasDraftStart: true,
        startNode: n0,
        existingNodes: const [n0, n1, nFar],
        existingSegments: [seg01],
      );
      expect(teeHint, 'Врезать тройник / замкнуть кольцо');

      // На дом → «Подключить к дому ул. Мира, 12»
      final houseHint = computeSnapActionHint(
        snap: SnapTarget(
          kind: SnapTargetKind.location,
          point: LatLng(loc.latitude, loc.longitude),
          distancePx: 5,
          label: loc.name,
          location: loc,
        ),
        hasDraftStart: true,
        startNode: n1,
        existingNodes: const [n0, n1, nFar],
        existingSegments: [seg01],
      );
      expect(houseHint, 'Подключить к дому ул. Мира, 12');
    });

    test('Стык (сменить трубу) + замыкание кольца на узел + автоматическая врезка тройника в середину сегмента', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      final container = ProviderContainer(
        overrides: [
          syncRepositoryProvider.overrideWithValue(repo),
          isOfflineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(networkEditorProvider.notifier);
      ctrl.enterEditor(initialAimMode: AimInputMode.directTap);

      final bh = BoilerHouseResponse(
        id: 1,
        address: 'Котельная №1',
        latitude: 42.98000,
        longitude: 47.50000,
        createdAt: '2026-01-01T00:00:00Z',
      );

      // 1. Ставим кисть №1: Ду 150 • Сталь ППУ-ПЭ (#1D6FE2)
      ctrl.setActiveBrush(
        const PipeBrushPreset(
          dnSupplyMm: 150,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.ppuPe,
          layingMethod: LayingMethod.channelless,
        ),
      );
      ctrl.addDrawPoint(
        const LatLng(42.98000, 47.50000),
        SnapTarget(
          kind: SnapTargetKind.boilerHouse,
          point: const LatLng(42.98000, 47.50000),
          distancePx: 1,
          label: bh.address,
          boilerHouse: bh,
        ),
        const [],
      );
      ctrl.addDrawPoint(const LatLng(42.98100, 47.50000), null, const []);

      // 2. Жмём «Стык (сменить трубу)» -> участок №1 сохранён, открыт пикер, сразу тянем дальше от стыка!
      final j1 = await ctrl.commitJunctionAndContinue(
        existingNodes: await repo.getActiveNetworkNodes(),
      );
      expect(j1, isNotNull);
      expect(j1!.savedSegment.dnSupplyMm, 150);
      expect(j1.savedSegment.insulationType, InsulationType.ppuPe);
      expect(j1.junctionNode.nodeType, NetworkNodeType.junction);
      expect(container.read(networkEditorProvider).showBrushPicker, isTrue);
      expect(
        container.read(networkEditorProvider).startNode?.localUuid,
        j1.junctionNode.localUuid,
      );

      // 3. Меняем трубу на Ду 100 • Сталь в минвате (#B48400) и идём дальше до Стыка №2
      ctrl.setActiveBrush(
        const PipeBrushPreset(
          dnSupplyMm: 100,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.mineralWool,
          layingMethod: LayingMethod.channel,
        ),
        closePicker: true,
      );
      ctrl.addDrawPoint(const LatLng(42.98100, 47.50150), null, await repo.getActiveNetworkNodes());
      final j2 = await ctrl.commitJunctionAndContinue(
        existingNodes: await repo.getActiveNetworkNodes(),
      );
      expect(j2, isNotNull);
      expect(j2!.savedSegment.dnSupplyMm, 100);
      expect(j2.savedSegment.insulationType, InsulationType.mineralWool);
      // Цвета соседних участков строго различаются и без красного
      final c1 = resolveNormalPipeColor(j1.savedSegment, NetworkColorMode.material);
      final c2 = resolveNormalPipeColor(j2.savedSegment, NetworkColorMode.material);
      expect(c1, isNot(equals(c2)));
      expect(_isRedHue(c1), isFalse);
      expect(_isRedHue(c2), isFalse);

      // 4. Замыкаем кольцо от Стыка №2 обратно на Котельную (клик по магниту котельной)
      final nodesBeforeRing = await repo.getActiveNetworkNodes();
      final segsBeforeRing = await repo.getActivePipeSegments();
      final boilerNode = nodesBeforeRing.firstWhere((n) => n.nodeType == NetworkNodeType.boilerHouse);
      ctrl.addDrawPoint(const LatLng(42.98000, 47.50150), null, nodesBeforeRing);
      final ringRes = await ctrl.completeSegmentToSnap(
        endSnap: SnapTarget(
          kind: SnapTargetKind.node,
          point: boilerNode.latLng,
          distancePx: 2,
          label: boilerNode.displayName,
          node: boilerNode,
        ),
        existingNodes: nodesBeforeRing,
        existingSegments: segsBeforeRing,
      );
      expect(ringRes, isNotNull);
      expect(ringRes!.closedRing, isTrue);
      expect(ringRes.insertedTee, isFalse);
      expect(ringRes.endNode.localUuid, boilerNode.localUuid);

      // 5. Врезка тройника в середину существующего Участка №1 (авторазрез на 2 куска + стыковка!)
      ctrl.startContinueFromNode(j2.junctionNode);
      ctrl.addDrawPoint(const LatLng(42.98050, 47.50080), null, await repo.getActiveNetworkNodes());
      final nodesBeforeTee = await repo.getActiveNetworkNodes();
      final segsBeforeTee = await repo.getActivePipeSegments();
      final teeRes = await ctrl.completeSegmentToSnap(
        endSnap: SnapTarget(
          kind: SnapTargetKind.segmentEdge,
          point: const LatLng(42.98050, 47.50000),
          distancePx: 3,
          label: j1.savedSegment.shortMapLabel,
          segment: j1.savedSegment,
        ),
        existingNodes: nodesBeforeTee,
        existingSegments: segsBeforeTee,
      );
      expect(teeRes, isNotNull);
      expect(teeRes!.insertedTee, isTrue);
      expect(teeRes.closedRing, isTrue);
      expect(teeRes.endNode.nodeType, NetworkNodeType.tee);

      // Участок №1 поделился на 2 части, плюс участок №2, кольцо №3 и новая перемычка №4 = 5 активных сегментов
      final finalSegs = await repo.getActivePipeSegments();
      expect(finalSegs.length, 5);
      // Ни один активный сегмент не ссылается на удалённый j1; в узел tee входят ровно 3 сегмента!
      final connectedToTee = finalSegs.where(
        (s) =>
            s.startNodeLocalUuid == teeRes.endNode.localUuid ||
            s.endNodeLocalUuid == teeRes.endNode.localUuid,
      );
      expect(connectedToTee.length, 3);
    });

    testWidgets('NetworkEditorOverlay показывает подсказки, селектор текущей трубы, тумблер пунктиров и кнопку Стык', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      bool hideToggled = false;
      bool pickerToggled = false;
      bool junctionPressed = false;
      bool finishPressed = false;

      const drawingState = NetworkEditorState(
        isActive: true,
        tool: NetworkEditorTool.drawSegment,
        aimMode: AimInputMode.directTap,
        draftPoints: [
          LatLng(42.9800, 47.5000),
          LatLng(42.9808, 47.5000),
        ],
        aimCoordinate: LatLng(42.9812, 47.5000),
        activeBrush: PipeBrushPreset(
          dnSupplyMm: 150,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.ppuPe,
          layingMethod: LayingMethod.channelless,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                NetworkEditorOverlay(
                  state: drawingState,
                  onExit: () {},
                  onSelectTool: (_) {},
                  onToggleAimMode: () {},
                  onToggleHideSchematicLines: () => hideToggled = true,
                  onUndo: () {},
                  onCancelChain: () {},
                  onAddPointAtCrosshair: () {},
                  onCommitJunctionAndSwitchPipe: () => junctionPressed = true,
                  onFinishSegment: () => finishPressed = true,
                  onPlaceChamberAtCrosshair: () {},
                  onCommitVertices: () {},
                  onExecuteScissorsSplit: () {},
                  onSelectBrush: (_) {},
                  onToggleBrushPicker: () => pickerToggled = true,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('network_editor_step_hint')), findsOneWidget);
      expect(find.textContaining('Стык (сменить трубу)'), findsWidgets);
      expect(find.byKey(const ValueKey('editor_brush_selector_pill')), findsOneWidget);
      expect(find.textContaining('Ду150 • Сталь э/с • ППУ-ПЭ'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('editor_hide_schematic_btn')));
      await tester.tap(find.byKey(const ValueKey('editor_brush_selector_pill')));
      await tester.tap(find.byKey(const ValueKey('editor_junction_switch_btn')));
      await tester.tap(find.byKey(const ValueKey('editor_finish_segment_btn')));
      await tester.pump();

      expect(hideToggled, isTrue);
      expect(pickerToggled, isTrue);
      expect(junctionPressed, isTrue);
      expect(finishPressed, isTrue);
    });
  });

  group('4. Регрессии аудита: анти-залипание hover, взаимное закрытие карточек, 2-я ветка и отмена врезки', () {
    test('shouldComputeSegmentHover запрещает hover во время drag, зажатой кнопки или открытой мини-карточки', () {
      // В обычном режиме с пустым экраном и правом чтения — hover разрешён
      expect(
        shouldComputeSegmentHover(
          isEditorActive: false,
          isMenuOpen: false,
          isDraggingMap: false,
          pointerButtons: 0,
          hasOpenMiniCard: false,
          canReadNetwork: true,
        ),
        isTrue,
      );
      // При drag карты — запрещён
      expect(
        shouldComputeSegmentHover(
          isEditorActive: false,
          isMenuOpen: false,
          isDraggingMap: true,
          pointerButtons: 0,
          hasOpenMiniCard: false,
          canReadNetwork: true,
        ),
        isFalse,
      );
      // При зажатой ЛКМ (pointerButtons != 0) — запрещён
      expect(
        shouldComputeSegmentHover(
          isEditorActive: false,
          isMenuOpen: false,
          isDraggingMap: false,
          pointerButtons: 1,
          hasOpenMiniCard: false,
          canReadNetwork: true,
        ),
        isFalse,
      );
      // При открытой мини-карточке (котельной, дома или участка) — запрещён
      expect(
        shouldComputeSegmentHover(
          isEditorActive: false,
          isMenuOpen: false,
          isDraggingMap: false,
          pointerButtons: 0,
          hasOpenMiniCard: true,
          canReadNetwork: true,
        ),
        isFalse,
      );
      // При активном редакторе или открытом меню — запрещён
      expect(
        shouldComputeSegmentHover(
          isEditorActive: true,
          isMenuOpen: false,
          isDraggingMap: false,
          pointerButtons: 0,
          hasOpenMiniCard: false,
          canReadNetwork: true,
        ),
        isFalse,
      );
      expect(
        shouldComputeSegmentHover(
          isEditorActive: false,
          isMenuOpen: true,
          isDraggingMap: false,
          pointerButtons: 0,
          hasOpenMiniCard: false,
          canReadNetwork: true,
        ),
        isFalse,
      );
    });

    testWidgets('Взаимное закрытие мини-карточек в едином слоте: Котельная <-> Участок <-> Дом не накладываются', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final bh = BoilerHouseResponse(
        id: 1,
        address: 'Котельная №1',
        latitude: 42.9800,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final seg = PipeSegmentModel(
        localUuid: 'seg-slot-1',
        startNodeLocalUuid: 'n0',
        endNodeLocalUuid: 'n1',
        name: 'Котельная №1 → ТК-1',
        coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        calculatedLengthM: 111.0,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: _MutualMiniCardSlotHarness(boilerHouse: bh, segment: seg),
        ),
      );

      // Открываем мини-карточку котельной
      await tester.tap(find.byKey(const ValueKey('slot_tap_bh')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('boiler_house_mini_card_surface')), findsOneWidget);
      expect(find.byKey(const ValueKey('pipe_segment_mini_card_surface')), findsNothing);
      final bhPos = tester.getTopLeft(find.byKey(const ValueKey('boiler_house_mini_card_surface')));

      // Кликаем по участку трубы -> котельная закрывается, участок появляется в ТОМ ЖЕ слоте
      await tester.tap(find.byKey(const ValueKey('slot_tap_seg')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('boiler_house_mini_card_surface')), findsNothing);
      expect(find.byKey(const ValueKey('pipe_segment_mini_card_surface')), findsOneWidget);
      final segPos = tester.getTopLeft(find.byKey(const ValueKey('pipe_segment_mini_card_surface')));
      expect(segPos, equals(bhPos));

      // Кликаем обратно по котельной -> участок закрывается
      await tester.tap(find.byKey(const ValueKey('slot_tap_bh')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('boiler_house_mini_card_surface')), findsOneWidget);
      expect(find.byKey(const ValueKey('pipe_segment_mini_card_surface')), findsNothing);
    });

    test('Смена трубы через Стык и замыкание кольца в середину ДРУГОЙ ветки делит её на 2 сегмента с узлом tee', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      final container = ProviderContainer(
        overrides: [
          syncRepositoryProvider.overrideWithValue(repo),
          isOfflineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(networkEditorProvider.notifier);
      ctrl.enterEditor(initialAimMode: AimInputMode.directTap);

      // Подготовим Ветку A от Котельной до ТК-А (Ду 200 • ППУ-ПЭ)
      const bhNode = NetworkNodeModel(
        localUuid: 'bh-node',
        nodeType: NetworkNodeType.boilerHouse,
        name: 'Котельная №1',
        boilerHouseId: 1,
        latitude: 42.98000,
        longitude: 47.50000,
      );
      const tkA = NetworkNodeModel(
        localUuid: 'tk-a',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-А',
        boilerHouseId: 1,
        latitude: 42.98200,
        longitude: 47.50000,
      );
      final branchA = PipeSegmentModel(
        localUuid: 'branch-a',
        boilerHouseId: 1,
        startNodeLocalUuid: 'bh-node',
        endNodeLocalUuid: 'tk-a',
        name: 'Котельная №1 → ТК-А',
        coordinates: const [LatLng(42.98000, 47.50000), LatLng(42.98200, 47.50000)],
        calculatedLengthM: 222.0,
        dnSupplyMm: 200,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        isDraft: false,
      );
      await repo.saveLocalNetworkMutation(
        upsertNodes: const [bhNode, tkA],
        upsertSegments: [branchA],
      );

      // Начинаем Ветку B от той же Котельной, ставим 2 поворота и жмём «Стык (сменить трубу)»
      ctrl.setActiveBrush(
        const PipeBrushPreset(
          dnSupplyMm: 150,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.ppuPe,
        ),
      );
      ctrl.addDrawPoint(
        bhNode.latLng,
        SnapTarget(
          kind: SnapTargetKind.node,
          point: bhNode.latLng,
          distancePx: 1,
          label: bhNode.displayName,
          node: bhNode,
        ),
        await repo.getActiveNetworkNodes(),
      );
      ctrl.addDrawPoint(const LatLng(42.98000, 47.50120), null, await repo.getActiveNetworkNodes());
      ctrl.addDrawPoint(const LatLng(42.98100, 47.50120), null, await repo.getActiveNetworkNodes());

      final j1 = await ctrl.commitJunctionAndContinue(
        existingNodes: await repo.getActiveNetworkNodes(),
      );
      expect(j1, isNotNull);

      // Меняем Ду/материал на Ду 100 • Полимер PEX (фиолетовый) и ведём к середине Ветки A
      ctrl.setActiveBrush(
        const PipeBrushPreset(
          dnSupplyMm: 100,
          material: PipeMaterial.pexFlex,
          insulationType: InsulationType.ppuPe,
        ),
        closePicker: true,
      );
      final midSnapA = SnapTarget(
        kind: SnapTargetKind.segmentEdge,
        point: const LatLng(42.98100, 47.50000),
        distancePx: 2,
        label: branchA.shortMapLabel,
        segment: branchA,
      );
      final hint = computeSnapActionHint(
        snap: midSnapA,
        hasDraftStart: true,
        startNode: container.read(networkEditorProvider).startNode,
        existingNodes: await repo.getActiveNetworkNodes(),
        existingSegments: await repo.getActivePipeSegments(),
      );
      expect(hint, 'Врезать тройник / замкнуть кольцо');

      final res = await ctrl.completeSegmentToSnap(
        endSnap: midSnapA,
        existingNodes: await repo.getActiveNetworkNodes(),
        existingSegments: await repo.getActivePipeSegments(),
      );
      expect(res, isNotNull);
      expect(res!.insertedTee, isTrue);
      expect(res.closedRing, isTrue);
      expect(res.endNode.nodeType, NetworkNodeType.tee);
      expect(res.savedSegment.dnSupplyMm, 100);
      expect(res.savedSegment.material, PipeMaterial.pexFlex);

      // Ветка A поделилась на 2 части (с сохранением Ду 200) + 2 сегмента новой ветки = 4 активных сегмента
      final segs = await repo.getActivePipeSegments();
      expect(segs.length, 4);
      expect(segs.where((s) => s.localUuid == branchA.localUuid), isEmpty);
      final atTee = segs.where(
        (s) => s.startNodeLocalUuid == res.endNode.localUuid || s.endNodeLocalUuid == res.endNode.localUuid,
      );
      expect(atTee.length, 3);
    });

    test('Отмена после врезки в ребро (Esc / Сброс / отмена шторки) НЕ оставляет лишнего пустого tee-узла', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);

      final container = ProviderContainer(
        overrides: [
          syncRepositoryProvider.overrideWithValue(repo),
          isOfflineProvider.overrideWithValue(true),
        ],
      );
      addTearDown(container.dispose);

      const n0 = NetworkNodeModel(
        localUuid: 'orig-n0',
        nodeType: NetworkNodeType.boilerHouse,
        name: 'Котельная №1',
        boilerHouseId: 1,
        latitude: 42.98000,
        longitude: 47.50000,
      );
      const n1 = NetworkNodeModel(
        localUuid: 'orig-n1',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-1',
        boilerHouseId: 1,
        latitude: 42.98200,
        longitude: 47.50000,
      );
      final origSeg = PipeSegmentModel(
        localUuid: 'orig-seg',
        boilerHouseId: 1,
        startNodeLocalUuid: 'orig-n0',
        endNodeLocalUuid: 'orig-n1',
        coordinates: const [LatLng(42.98000, 47.50000), LatLng(42.98200, 47.50000)],
        calculatedLengthM: 222.0,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        isDraft: false,
      );
      await repo.saveLocalNetworkMutation(
        upsertNodes: const [n0, n1],
        upsertSegments: [origSeg],
      );

      final ctrl = container.read(networkEditorProvider.notifier);
      ctrl.enterEditor(initialAimMode: AimInputMode.directTap);

      // 1. Начинаем новую ветку от середины существующей трубы
      final started = ctrl.startBranchFromSegmentEdge(
        targetSegment: origSeg,
        cutPoint: const LatLng(42.98100, 47.50000),
      );
      expect(started, isTrue);
      ctrl.addDrawPoint(const LatLng(42.98100, 47.50090), null, await repo.getActiveNetworkNodes());

      // Пока участок не сохранён — в БД 0 изменений (никакого разреза и лишнего tee!)
      expect((await repo.getActivePipeSegments()).length, 1);
      expect((await repo.getActiveNetworkNodes()).length, 2);

      // 2. Нажимаем Esc / Сброс -> старая труба полностью нетронута, 0 лишних узлов tee
      ctrl.cancelCurrentChain();
      expect(container.read(networkEditorProvider).draftPoints, isEmpty);
      expect(container.read(networkEditorProvider).startSnap, isNull);
      final segsAfterCancel = await repo.getActivePipeSegments();
      final nodesAfterCancel = await repo.getActiveNetworkNodes();
      expect(segsAfterCancel.length, 1);
      expect(segsAfterCancel.first.localUuid, origSeg.localUuid);
      expect(nodesAfterCancel.length, 2);
      expect(nodesAfterCancel.where((n) => n.nodeType == NetworkNodeType.tee), isEmpty);

      // 3. Повторяем врезку, строим draft (как при открытии PipeSegmentSheet) и имитируем «Отмена» в шторке
      ctrl.startBranchFromSegmentEdge(
        targetSegment: origSeg,
        cutPoint: const LatLng(42.98100, 47.50000),
      );
      ctrl.addDrawPoint(const LatLng(42.98100, 47.50090), null, await repo.getActiveNetworkNodes());
      final draft = ctrl.buildFinishedSegmentDraft(
        endNodeType: NetworkNodeType.heatChamber,
        existingNodes: await repo.getActiveNetworkNodes(),
      );
      expect(draft, isNotNull);
      expect(draft!.pendingStartEdgeCut, isNotNull);
      // До реального сохранения в БД по-прежнему 0 лишних узлов и 1 старый сегмент!
      expect((await repo.getActivePipeSegments()).length, 1);
      expect((await repo.getActiveNetworkNodes()).where((n) => n.nodeType == NetworkNodeType.tee), isEmpty);

      // 4. Теперь реально сохраняем ветку -> только сейчас исходная труба делится на 2 с узлом tee!
      final savedBranch = await ctrl.saveSegmentAndNodes(
        segment: draft.segment,
        upsertNodes: draft.newlyCreatedNodes,
        pendingStartEdgeCut: draft.pendingStartEdgeCut,
      );
      final finalSegs = await repo.getActivePipeSegments();
      final finalNodes = await repo.getActiveNetworkNodes();
      final teeNodes = finalNodes.where((n) => n.nodeType == NetworkNodeType.tee).toList();
      expect(teeNodes.length, 1);
      expect(finalSegs.length, 3);
      expect(savedBranch.startNodeLocalUuid, teeNodes.first.localUuid);
      final attachedToTee = finalSegs.where(
        (s) => s.startNodeLocalUuid == teeNodes.first.localUuid || s.endNodeLocalUuid == teeNodes.first.localUuid,
      );
      expect(attachedToTee.length, 3);
    });

    testWidgets('Диспетчер без прав записи: кнопка «Редактор сетей» скрыта, а легенда и фильтр котельной работают', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                NetworkLegendPill(
                  mode: NetworkColorMode.material,
                  segmentsCount: 4,
                  showEditorButton: false,
                  onOpenEditor: () {},
                  onModeChanged: (_) {},
                ),
                BoilerHouseMiniCard(
                  boilerHouse: BoilerHouseResponse(
                    id: 1,
                    address: 'Котельная №1',
                    latitude: 42.98,
                    longitude: 47.50,
                    createdAt: '2026-01-01T00:00:00Z',
                  ),
                  metrics: BoilerHouseMetrics.fromMapData(
                    BoilerHouseResponse(
                      id: 1,
                      address: 'Котельная №1',
                      latitude: 42.98,
                      longitude: 47.50,
                      createdAt: '2026-01-01T00:00:00Z',
                    ),
                    MapDataState(),
                  ),
                  onOpenFullCard: () {},
                  onClose: () {},
                  onToggleFilterNetwork: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Кнопка «Редактор сетей» скрыта, легенда режимов и фильтр на мини-карточке котельной видны
      expect(find.text('Редактор сетей'), findsNothing);
      expect(find.text('Материал'), findsOneWidget);
      expect(find.byKey(const ValueKey('boiler_mini_card_filter_btn')), findsOneWidget);
    });
  });

  group('5. Ровные углы (0°/45°/90°), клик по старой схематической линии и локальный API_BASE_URL', () {
    test('snapScreenPointToOrthoAngles выравнивает углы к 0°, 45° и 90° в screen-space', () {
      const anchor = Offset(100, 100);

      // Почти горизонталь (~6°) -> строго 0° (dy == 0)
      final h = snapScreenPointToOrthoAngles(
        anchorScreenPoint: anchor,
        rawScreenPoint: const Offset(200, 110),
      );
      expect(h.snappedAngleDeg, 0);
      expect(h.snappedScreenPoint.dy, closeTo(100.0, 0.01));
      expect(h.snappedScreenPoint.dx, greaterThan(200.0));

      // Почти вертикаль (~84°) -> строго 90° (dx == 100)
      final v = snapScreenPointToOrthoAngles(
        anchorScreenPoint: anchor,
        rawScreenPoint: const Offset(108, 220),
      );
      expect(v.snappedAngleDeg, 90);
      expect(v.snappedScreenPoint.dx, closeTo(100.0, 0.01));
      expect(v.snappedScreenPoint.dy, greaterThan(220.0));

      // Почти диагональ (~42°) -> строго 45° (|dx| == |dy|)
      final d = snapScreenPointToOrthoAngles(
        anchorScreenPoint: anchor,
        rawScreenPoint: const Offset(190, 180),
      );
      expect(d.snappedAngleDeg, 45);
      expect(
        (d.snappedScreenPoint.dx - anchor.dx).abs(),
        closeTo((d.snappedScreenPoint.dy - anchor.dy).abs(), 0.01),
      );
    });

    test('hitTestSchematicLinesAtScreenPoint находит старую прямую, игнорирует подключённые дома и промахи', () {
      final bh = BoilerHouseResponse(
        id: 1,
        address: 'Котельная №1',
        latitude: 42.9800,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final locUnconnected = SavedLocationResponse(
        id: 10,
        name: 'ул. Ленина, 1',
        boilerHouseId: 1,
        latitude: 42.9820,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final locConnected = SavedLocationResponse(
        id: 11,
        name: 'ул. Ленина, 2',
        boilerHouseId: 1,
        latitude: 42.9800,
        longitude: 47.5020,
        createdAt: '2026-01-01T00:00:00Z',
      );

      Offset project(LatLng p) {
        if ((p.latitude - 42.9800).abs() < 1e-6 && (p.longitude - 47.5000).abs() < 1e-6) {
          return const Offset(100, 100);
        }
        if ((p.latitude - 42.9820).abs() < 1e-6) return const Offset(100, 300);
        return const Offset(300, 100);
      }

      // Клик рядом с серединой прямой к неподключённому дому -> попадание!
      final hit = hitTestSchematicLinesAtScreenPoint(
        tapScreenPoint: const Offset(108, 200),
        project: project,
        boilerHouses: [bh],
        locations: [locUnconnected, locConnected],
        connectedLocationIds: const {11},
      );
      expect(hit, isNotNull);
      expect(hit!.location.id, 10);
      expect(hit.boilerHouse.id, 1);

      // Клик по прямой к уже подключённому дому (id=11) -> null!
      final skipConnected = hitTestSchematicLinesAtScreenPoint(
        tapScreenPoint: const Offset(200, 100),
        project: project,
        boilerHouses: [bh],
        locations: [locUnconnected, locConnected],
        connectedLocationIds: const {11},
      );
      expect(skipConnected, isNull);
    });

    testWidgets('SchematicLineMiniCard + startFromBoilerHouse + кнопка 90°/45° на панели', (tester) async {
      final bh = BoilerHouseResponse(
        id: 7,
        address: 'Котельная №7',
        latitude: 42.9800,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final loc = SavedLocationResponse(
        id: 70,
        name: 'ул. Победы, 3',
        boilerHouseId: 7,
        latitude: 42.9815,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);

      bool orthoToggled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                SchematicLineMiniCard(
                  hit: SchematicConnectionHit(
                    boilerHouse: bh,
                    location: loc,
                    distancePx: 4,
                    straightLengthM: 165,
                  ),
                  onClose: () {},
                  onStartRealRoute: () {
                    container.read(networkEditorProvider.notifier).startFromBoilerHouse(
                          bh,
                          existingNodes: const [],
                          initialAimMode: AimInputMode.directTap,
                        );
                  },
                ),
                NetworkEditorOverlay(
                  state: const NetworkEditorState(
                    isActive: true,
                    tool: NetworkEditorTool.drawSegment,
                    aimMode: AimInputMode.directTap,
                  ),
                  onExit: () {},
                  onSelectTool: (_) {},
                  onToggleAimMode: () {},
                  onToggleHideSchematicLines: () {},
                  onToggleOrthoSnap: () {
                    orthoToggled = true;
                    container.read(networkEditorProvider.notifier).toggleOrthoSnap();
                  },
                  onUndo: () {},
                  onCancelChain: () {},
                  onAddPointAtCrosshair: () {},
                  onCommitJunctionAndSwitchPipe: () {},
                  onFinishSegment: () {},
                  onPlaceChamberAtCrosshair: () {},
                  onCommitVertices: () {},
                  onExecuteScissorsSplit: () {},
                  onSelectBrush: (_) {},
                  onToggleBrushPicker: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Схематическая связь (свойства трубы не заданы)'), findsOneWidget);
      expect(find.byKey(const ValueKey('schematic_start_real_route_btn')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('schematic_start_real_route_btn')));
      await tester.tap(find.byKey(const ValueKey('editor_ortho_snap_btn')));
      await tester.pump();

      final st = container.read(networkEditorProvider);
      expect(st.isActive, isTrue);
      expect(st.draftPoints.length, 1);
      expect(st.startSnap?.boilerHouse?.id, 7);
      expect(st.hideSchematicLines, isTrue);
      expect(orthoToggled, isTrue);
      expect(st.orthoSnapEnabled, isTrue);
    });

    test('ServerEntry.normalizeURL корректно нормализует локальный http://127.0.0.1:8000', () {
      expect(
        ServerEntry.normalizeURL('http://127.0.0.1:8000'),
        'http://127.0.0.1:8000/api/v1',
      );
      expect(
        ServerEntry.normalizeURL('http://127.0.0.1:8000/api/v1/'),
        'http://127.0.0.1:8000/api/v1',
      );
    });
  });
}

class _MutualMiniCardSlotHarness extends StatefulWidget {
  final BoilerHouseResponse boilerHouse;
  final PipeSegmentModel segment;

  const _MutualMiniCardSlotHarness({
    required this.boilerHouse,
    required this.segment,
  });

  @override
  State<_MutualMiniCardSlotHarness> createState() => _MutualMiniCardSlotHarnessState();
}

class _MutualMiniCardSlotHarnessState extends State<_MutualMiniCardSlotHarness> {
  BoilerHouseResponse? _selectedBh;
  PipeSegmentModel? _selectedSeg;

  @override
  Widget build(BuildContext context) {
    final metrics = BoilerHouseMetrics.fromMapData(
      widget.boilerHouse,
      MapDataState(boilerHouses: [widget.boilerHouse], pipeSegments: [widget.segment]),
    );

    Widget activeSlot = const SizedBox.shrink();
    if (_selectedBh != null) {
      activeSlot = Positioned(
        top: 84,
        left: 20,
        child: BoilerHouseMiniCard(
          boilerHouse: _selectedBh!,
          metrics: metrics,
          onOpenFullCard: () {},
          onClose: () => setState(() => _selectedBh = null),
        ),
      );
    } else if (_selectedSeg != null) {
      activeSlot = Positioned(
        top: 84,
        left: 20,
        child: PipeSegmentMiniCard(
          segment: _selectedSeg!,
          onOpenFullCard: () {},
          onClose: () => setState(() => _selectedSeg = null),
        ),
      );
    }

    return Scaffold(
      body: Stack(
        children: [
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ElevatedButton(
                  key: const ValueKey('slot_tap_bh'),
                  onPressed: () => setState(() {
                    _selectedSeg = null;
                    _selectedBh = widget.boilerHouse;
                  }),
                  child: const Text('Tap BH'),
                ),
                const SizedBox(width: 12),
                ElevatedButton(
                  key: const ValueKey('slot_tap_seg'),
                  onPressed: () => setState(() {
                    _selectedBh = null;
                    _selectedSeg = widget.segment;
                  }),
                  child: const Text('Tap Seg'),
                ),
              ],
            ),
          ),
          activeSlot,
        ],
      ),
    );
  }
}

class _SegmentTwoStepHarness extends StatefulWidget {
  final PipeSegmentModel segment;
  final VoidCallback onContinue;

  const _SegmentTwoStepHarness({
    required this.segment,
    required this.onContinue,
  });

  @override
  State<_SegmentTwoStepHarness> createState() => _SegmentTwoStepHarnessState();
}

class _SegmentTwoStepHarnessState extends State<_SegmentTwoStepHarness> {
  PipeSegmentModel? _selected;

  void _openSheet(PipeSegmentModel seg) {
    showModalBottomSheet<PipeSegmentSheetResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PipeSegmentSheet(
        segment: seg,
        canWrite: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Center(
            child: ElevatedButton(
              key: const ValueKey('fake_pipe_segment_tap_target'),
              onPressed: () => setState(() => _selected = widget.segment),
              child: const Text('Tap Pipe Segment'),
            ),
          ),
          if (_selected != null)
            Positioned(
              top: 84,
              left: 20,
              child: PipeSegmentMiniCard(
                segment: _selected!,
                onOpenFullCard: () => _openSheet(_selected!),
                onClose: () => setState(() => _selected = null),
                onContinueFromEnd: widget.onContinue,
              ),
            ),
        ],
      ),
    );
  }
}
