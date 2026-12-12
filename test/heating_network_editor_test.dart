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
import 'package:teploservice_flutter/providers/network_editor_controller.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/utils/heating_network_geometry.dart';
import 'package:teploservice_flutter/utils/heating_network_styles.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_editor_overlay.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_legend_pill.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_node_sheet.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_mini_card.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_sheet.dart';

void main() {
  group('Phase 5: Интерактивный конструктор трасс, Snapping 20 pt, Ножницы и паспорта', () {
    test('Snapping 20 pt: приоритет Узел > Котельная > Дом и промах вне радиуса', () {
      const node = NetworkNodeModel(
        localUuid: 'tk-1',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-1',
        latitude: 42.9810,
        longitude: 47.5000,
      );
      final bh = BoilerHouseResponse(
        id: 1,
        address: 'Котельная №1',
        latitude: 42.9800,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final loc = SavedLocationResponse(
        id: 50,
        name: 'ул. Ленина, 10',
        latitude: 42.9820,
        longitude: 47.5000,
        createdAt: '2026-01-01T00:00:00Z',
      );

      Offset project(LatLng p) {
        if ((p.latitude - 42.9800).abs() < 1e-6) return const Offset(100, 100);
        if ((p.latitude - 42.9810).abs() < 1e-6) return const Offset(100, 200);
        return const Offset(100, 300);
      }

      LatLng unproject(Offset o) => const LatLng(42.9805, 47.5000);

      // В радиусе 18 pt от Котельной -> примагничивается к Котельной
      final snapBh = findSnapTargetAtScreenPoint(
        cursorScreenPoint: const Offset(118, 100),
        project: project,
        unproject: unproject,
        nodes: const [node],
        boilerHouses: [bh],
        locations: [loc],
      );
      expect(snapBh?.kind, SnapTargetKind.boilerHouse);
      expect(snapBh?.boilerHouse?.id, 1);

      // В радиусе 15 pt от ТК-1 -> примагничивается к узлу ТК-1
      final snapNode = findSnapTargetAtScreenPoint(
        cursorScreenPoint: const Offset(115, 200),
        project: project,
        unproject: unproject,
        nodes: const [node],
        boilerHouses: [bh],
        locations: [loc],
      );
      expect(snapNode?.kind, SnapTargetKind.node);
      expect(snapNode?.node?.localUuid, 'tk-1');

      // В радиусе 10 pt от Дома -> примагничивается к Дому
      final snapLoc = findSnapTargetAtScreenPoint(
        cursorScreenPoint: const Offset(100, 310),
        project: project,
        unproject: unproject,
        nodes: const [node],
        boilerHouses: [bh],
        locations: [loc],
      );
      expect(snapLoc?.kind, SnapTargetKind.location);
      expect(snapLoc?.location?.id, 50);

      // На расстоянии 25 pt -> промах (> 20 pt)
      final miss = findSnapTargetAtScreenPoint(
        cursorScreenPoint: const Offset(125, 100),
        project: project,
        unproject: unproject,
        nodes: const [node],
        boilerHouses: [bh],
        locations: [loc],
      );
      expect(miss, isNull);
    });

    test('полный сценарий контроллера: трасса №1 -> Продолжить -> правка вершин -> Ножницы на 3 куска', () async {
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
      ctrl.enterEditor();
      expect(container.read(networkEditorProvider).isActive, isTrue);

      final bh = BoilerHouseResponse(
        id: 1,
        address: 'Котельная №1',
        latitude: 42.98000,
        longitude: 47.50000,
        createdAt: '2026-01-01T00:00:00Z',
      );
      final loc = SavedLocationResponse(
        id: 77,
        name: 'ул. Гагарина, 5',
        boilerHouseId: 1,
        latitude: 42.98200,
        longitude: 47.50000,
        createdAt: '2026-01-01T00:00:00Z',
      );

      // 1. Старт от Котельной + поворот + ошибочный поворот + Undo
      ctrl.addDrawPoint(
        const LatLng(42.98000, 47.50000),
        SnapTarget(
          kind: SnapTargetKind.boilerHouse,
          point: const LatLng(42.98000, 47.50000),
          distancePx: 2,
          label: bh.address,
          boilerHouse: bh,
        ),
        const [],
      );
      ctrl.addDrawPoint(const LatLng(42.98060, 47.50020), null, const []);
      ctrl.addDrawPoint(const LatLng(42.98090, 47.50090), null, const []);
      expect(container.read(networkEditorProvider).draftPoints.length, 3);
      ctrl.undoLastStep();
      expect(container.read(networkEditorProvider).draftPoints.length, 2);

      // 2. Завершаем Участок №1 тепловой камерой ТК-1
      final draft1 = ctrl.buildFinishedSegmentDraft(
        endNodeType: NetworkNodeType.heatChamber,
        endNodeName: 'ТК-1',
        existingNodes: const [],
        fallbackEndPoint: const LatLng(42.98135, 47.50000),
      );
      expect(draft1, isNotNull);
      expect(draft1!.startNode.nodeType, NetworkNodeType.boilerHouse);
      expect(draft1.startNode.boilerHouseId, 1);
      expect(draft1.endNode.nodeType, NetworkNodeType.heatChamber);
      expect(draft1.segment.coordinates.length, 3);

      final saved1 = await ctrl.saveSegmentAndNodes(
        segment: draft1.segment.copyWith(
          dnSupplyMm: 150,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.ppuPe,
          layingMethod: LayingMethod.channelless,
          installYear: 2022,
        ),
        upsertNodes: draft1.newlyCreatedNodes,
      );
      expect(saved1.isDraft, isFalse);
      expect(container.read(networkEditorProvider).lastSavedTemplate?.dnSupplyMm, 150);

      // 3. Бесшовное «+ Продолжить трассу отсюда» от ТК-1 до Дома 77
      ctrl.startContinueFromNode(draft1.endNode, templateSegment: saved1);
      expect(container.read(networkEditorProvider).startNode?.localUuid, draft1.endNode.localUuid);

      final draft2 = ctrl.buildFinishedSegmentDraft(
        endNodeType: NetworkNodeType.buildingEntry,
        existingNodes: await repo.getActiveNetworkNodes(),
        endSnap: SnapTarget(
          kind: SnapTargetKind.location,
          point: const LatLng(42.98200, 47.50000),
          distancePx: 1,
          label: loc.name,
          location: loc,
        ),
      );
      expect(draft2, isNotNull);
      expect(draft2!.endNode.locationId, 77);
      final saved2 = await ctrl.saveSegmentAndNodes(
        segment: draft2.segment.copyWith(
          dnSupplyMm: 100,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.mineralWool,
          layingMethod: LayingMethod.channel,
        ),
        upsertNodes: draft2.newlyCreatedNodes,
      );
      expect(saved2.startNodeLocalUuid, draft1.endNode.localUuid);

      // 4. Правка вершин Участка №1: вставить, подвинуть, сохранить
      ctrl.startEditVertices(saved1);
      ctrl.insertIntermediateVertex(0, const LatLng(42.98030, 47.50010));
      expect(container.read(networkEditorProvider).editingVertices.length, 4);
      ctrl.moveIntermediateVertex(1, const LatLng(42.98035, 47.50015));
      final edited1 = await ctrl.commitEditedVertices();
      expect(edited1?.coordinates.length, 4);

      // 5. Инструмент «Ножницы» на Участке №1: 2 точки разреза -> 3 независимых сегмента
      ctrl.startScissors(edited1!);
      expect(ctrl.addScissorsCutPoint(const LatLng(42.98050, 47.50015)), isTrue);
      expect(ctrl.addScissorsCutPoint(const LatLng(42.98095, 47.50010)), isTrue);
      expect(container.read(networkEditorProvider).scissorsPreview?.pieces.length, 3);

      final splitRes = await ctrl.executeScissorsSplit();
      expect(splitRes, isNotNull);
      expect(splitRes!.createdNodes.length, 2);
      expect(splitRes.createdSegments.length, 3);

      // Итого в БД: 3 куска от Участка №1 + Участок №2 = 4 активных сегмента
      final finalSegs = await repo.getActivePipeSegments();
      expect(finalSegs.length, 4);
    });

    testWidgets('PipeSegmentSheet: «Заполнить как предыдущий» и «+ Продолжить трассу отсюда»', (tester) async {
      final template = PipeSegmentModel(
        localUuid: 'tpl-1',
        startNodeLocalUuid: 'n0',
        endNodeLocalUuid: 'n1',
        coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.9810, 47.5000)],
        calculatedLengthM: 111.0,
        dnSupplyMm: 150,
        material: PipeMaterial.steelWelded,
        insulationType: InsulationType.ppuPe,
        layingMethod: LayingMethod.channelless,
        installYear: 2022,
      );
      final draft = PipeSegmentModel(
        localUuid: 'seg-new',
        startNodeLocalUuid: 'n1',
        endNodeLocalUuid: 'n2',
        coordinates: const [LatLng(42.9810, 47.5000), LatLng(42.9820, 47.5000)],
        calculatedLengthM: 111.0,
        isDraft: true,
      );

      PipeSegmentSheetResult? captured;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    captured = await showModalBottomSheet<PipeSegmentSheetResult>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => PipeSegmentSheet(
                        segment: draft,
                        previousTemplate: template,
                        canWrite: true,
                        isNewSegment: true,
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Включаем «Заполнить как предыдущий участок» -> подставляются Ду150, Сталь э/с, ППУ-ПЭ
      await tester.tap(find.text('Заполнить как предыдущий участок'));
      await tester.pumpAndSettle();

      // Меняем 1 параметр — изоляцию на «Минвата»
      final minvataChip = find.text('Минвата');
      await tester.scrollUntilVisible(
        minvataChip,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(minvataChip);
      await tester.pumpAndSettle();

      // Нажимаем главную кнопку «+ Продолжить с другой трубой»
      await tester.tap(find.text('+ Продолжить с другой трубой'));
      await tester.pumpAndSettle();

      expect(captured, isNotNull);
      expect(captured!.continueFromEnd, isTrue);
      expect(captured!.savedSegment.dnSupplyMm, 150);
      expect(captured!.savedSegment.material, PipeMaterial.steelWelded);
      expect(captured!.savedSegment.insulationType, InsulationType.mineralWool);
      expect(captured!.savedSegment.isDraft, isFalse);
    });

    testWidgets('NetworkNodeSheet: переключение задвижки ТК и «+ Продолжить от узла»', (tester) async {
      const tk = NetworkNodeModel(
        localUuid: 'tk-14',
        nodeType: NetworkNodeType.heatChamber,
        name: 'ТК-14',
        latitude: 42.9810,
        longitude: 47.5000,
        valves: [
          ValveItem(
            id: 'v1',
            type: ValveType.gateValve,
            dnMm: 150,
            state: ValveState.holds,
            isOpen: true,
          ),
        ],
      );

      NetworkNodeSheetResult? captured;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    captured = await showModalBottomSheet<NetworkNodeSheetResult>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => const NetworkNodeSheet(
                        node: tk,
                        canWrite: true,
                      ),
                    );
                  },
                  child: const Text('OpenTK'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenTK'));
      await tester.pumpAndSettle();

      // Переключаем задвижку в положение «Закрыта»
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Закрыта'), findsOneWidget);

      await tester.tap(find.text('+ Продолжить от узла'));
      await tester.pumpAndSettle();

      expect(captured, isNotNull);
      expect(captured!.continueFromHere, isTrue);
      expect(captured!.savedNode.valves.single.isOpen, isFalse);
    });

    testWidgets(
      'PipeSegmentSheet: ручная корректировка длины 150 → 152 на главном экране, поправка и сохранение',
      (tester) async {
        final seg = PipeSegmentModel(
          localUuid: 'seg-len-1',
          startNodeLocalUuid: 'n1',
          endNodeLocalUuid: 'n2',
          coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.98135, 47.5000)],
          calculatedLengthM: 150.0,
          dnSupplyMm: 150,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.ppuPe,
          pipeCount: 2,
        );

        PipeSegmentSheetResult? captured;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () async {
                      captured = await showModalBottomSheet<PipeSegmentSheetResult>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => PipeSegmentSheet(
                          segment: seg,
                          canWrite: true,
                          isNewSegment: false,
                        ),
                      );
                    },
                    child: const Text('OpenLen'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OpenLen'));
        await tester.pumpAndSettle();

        // Поле ручной длины видно сразу, без раскрытия «Расширенного паспорта»
        final field = find.byKey(const ValueKey('segment_manual_length_field'));
        expect(field, findsOneWidget);
        expect(find.text('Авто по карте'), findsOneWidget);
        expect(find.textContaining('Трасса: 150 м • 2-тр: 300 м'), findsOneWidget);

        // Вводим 152 вместо 150
        await tester.enterText(field, '152');
        await tester.pumpAndSettle();

        expect(find.text('Уточнена вручную'), findsOneWidget);
        expect(find.textContaining('Трасса: 152 м (вруч.) • 2-тр: 304 м'), findsOneWidget);
        expect(find.textContaining('Поправка: +2 м'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('pipe_sheet_save_btn')));
        await tester.pumpAndSettle();

        expect(captured, isNotNull);
        expect(captured!.savedSegment.manualLengthM, 152.0);
        expect(captured!.savedSegment.effectiveLengthM, 152.0);
        expect(captured!.savedSegment.singlePipeLengthM, 304.0);
        expect(captured!.savedSegment.toBatchJson()['manual_length_m'], 152.0);
      },
    );

    testWidgets(
      'PipeSegmentSheet: валидация невалидной длины (0 / текст) и сброс к авто по карте',
      (tester) async {
        final seg = PipeSegmentModel(
          localUuid: 'seg-len-2',
          startNodeLocalUuid: 'n1',
          endNodeLocalUuid: 'n2',
          coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.98135, 47.5000)],
          calculatedLengthM: 150.0,
          manualLengthM: 152.0,
          dnSupplyMm: 150,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.ppuPe,
        );

        PipeSegmentSheetResult? captured;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () async {
                      captured = await showModalBottomSheet<PipeSegmentSheetResult>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => PipeSegmentSheet(
                          segment: seg,
                          canWrite: true,
                          isNewSegment: false,
                        ),
                      );
                    },
                    child: const Text('OpenReset'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OpenReset'));
        await tester.pumpAndSettle();

        final field = find.byKey(const ValueKey('segment_manual_length_field'));
        expect(find.text('Уточнена вручную'), findsOneWidget);

        // Вводим 0 -> должна быть ошибка и шторка не закрывается
        await tester.enterText(field, '0');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('pipe_sheet_save_btn')));
        await tester.pumpAndSettle();
        expect(captured, isNull);
        expect(find.textContaining('Введите длину больше 0'), findsOneWidget);

        // Нажимаем сброс к авто по карте
        await tester.tap(find.byKey(const ValueKey('segment_reset_manual_length_btn')));
        await tester.pumpAndSettle();
        expect(find.text('Авто по карте'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('pipe_sheet_save_btn')));
        await tester.pumpAndSettle();

        expect(captured, isNotNull);
        expect(captured!.savedSegment.manualLengthM, isNull);
        expect(captured!.savedSegment.effectiveLengthM, 150.0);
        // Явный null в toBatchJson гарантирует очистку manual_length_m на сервере
        final batchJson = captured!.savedSegment.toBatchJson();
        expect(batchJson.containsKey('manual_length_m'), isTrue);
        expect(batchJson['manual_length_m'], isNull);
      },
    );

    testWidgets(
      'PipeSegmentMiniCard: показывает ручную длину (152.5 м) и пометку про длину по карте',
      (tester) async {
        final seg = PipeSegmentModel(
          localUuid: 'seg-mini-len',
          startNodeLocalUuid: 'n1',
          endNodeLocalUuid: 'n2',
          coordinates: const [LatLng(42.9800, 47.5000), LatLng(42.98135, 47.5000)],
          calculatedLengthM: 150.0,
          manualLengthM: 152.5,
          dnSupplyMm: 150,
          material: PipeMaterial.steelWelded,
          insulationType: InsulationType.ppuPe,
          pipeCount: 2,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: PipeSegmentMiniCard(
                  segment: seg,
                  colorMode: NetworkColorMode.material,
                  onClose: () {},
                  onOpenFullCard: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('152.5 м (2-тр)'), findsOneWidget);
        expect(find.byKey(const ValueKey('pipe_mini_card_manual_length_note')), findsOneWidget);
        expect(find.text('Длина вручную (по карте 150 м)'), findsOneWidget);
      },
    );

    testWidgets(
      'NetworkEditorOverlay: пошаговый навигатор 1→2→3, памятка «Помощь» и типовые пресеты трубы',
      (tester) async {
        PipeBrushPreset? selectedBrush;
        int undoCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: NetworkEditorOverlay(
                state: const NetworkEditorState(
                  isActive: true,
                  tool: NetworkEditorTool.drawSegment,
                  aimMode: AimInputMode.directTap,
                  showBrushPicker: true,
                  draftPoints: [
                    LatLng(42.9800, 47.5000),
                    LatLng(42.9810, 47.5000),
                  ],
                ),
                onExit: () {},
                onSelectTool: (_) {},
                onToggleAimMode: () {},
                onToggleHideSchematicLines: () {},
                onUndo: () => undoCalls++,
                onCancelChain: () {},
                onAddPointAtCrosshair: () {},
                onCommitJunctionAndSwitchPipe: () {},
                onFinishSegment: () {},
                onPlaceChamberAtCrosshair: () {},
                onCommitVertices: () {},
                onExecuteScissorsSplit: () {},
                onSelectBrush: (b) => selectedBrush = b,
                onToggleBrushPicker: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('editor_visual_stepper')), findsOneWidget);
        expect(find.text('1. Старт'), findsOneWidget);
        expect(find.text('2. Повороты'), findsOneWidget);
        expect(find.text('3. Дом / Стык'), findsOneWidget);

        // Кнопка «Шаг назад» прямо на нижней панели действий
        await tester.tap(find.byKey(const ValueKey('editor_bottom_undo_btn')));
        expect(undoCalls, 1);

        // Выбор готовой типовой трубы в 1 нажатие
        await tester.tap(find.text('Квартальная Ду100 ППУ-ПЭ'));
        expect(selectedBrush, isNotNull);
        expect(selectedBrush!.dnSupplyMm, 100);
        expect(selectedBrush!.insulationType, InsulationType.ppuPe);

        // Открытие иллюстрированной памятки «Помощь»
        await tester.tap(find.byKey(const ValueKey('editor_help_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('network_drawing_help_sheet')), findsOneWidget);
        expect(find.text('Как легко проложить теплотрассу'), findsOneWidget);
        await tester.tap(find.text('Понятно, начать работу'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'PipeSegmentSheet: заполнение в 1 клик типовым шаблоном и подстройка длины +1 м без клавиатуры',
      (tester) async {
        const draft = PipeSegmentModel(
          localUuid: 'seg-preset-ux',
          startNodeLocalUuid: 'n1',
          endNodeLocalUuid: 'n2',
          coordinates: [LatLng(42.9800, 47.5000), LatLng(42.98135, 47.5000)],
          calculatedLengthM: 150.0,
          isDraft: true,
        );

        PipeSegmentSheetResult? captured;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () async {
                      captured = await showModalBottomSheet<PipeSegmentSheetResult>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => const PipeSegmentSheet(
                          segment: draft,
                          canWrite: true,
                          isNewSegment: true,
                        ),
                      );
                    },
                    child: const Text('OpenPresetUx'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OpenPresetUx'));
        await tester.pumpAndSettle();

        // Изначально баннер подсказывает, чего не хватает
        expect(find.byKey(const ValueKey('pipe_sheet_readiness_banner')), findsOneWidget);
        expect(find.textContaining('Укажите ниже: Диаметр (Ду), Материал, Изоляцию'), findsOneWidget);

        // 1 клик по шаблону «Квартальная Ду100 ППУ-ПЭ» заполняет все базовые свойства
        await tester.tap(find.byKey(const ValueKey('preset_dist_100')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Готово: Ду100 • ППУ-ПЭ'), findsOneWidget);

        // Два клика по кнопке «+1 м» переводят 150 -> 152 м без клавиатуры
        final plus1Btn = find.byKey(const ValueKey('segment_len_plus_1_btn'));
        await tester.tap(plus1Btn);
        await tester.pump();
        await tester.tap(plus1Btn);
        await tester.pumpAndSettle();

        expect(find.text('Уточнена вручную'), findsOneWidget);
        expect(find.textContaining('Трасса: 152 м (вруч.)'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('pipe_sheet_save_btn')));
        await tester.pumpAndSettle();

        expect(captured, isNotNull);
        expect(captured!.savedSegment.isDraft, isFalse);
        expect(captured!.savedSegment.dnSupplyMm, 100);
        expect(captured!.savedSegment.material, PipeMaterial.steelWelded);
        expect(captured!.savedSegment.insulationType, InsulationType.ppuPe);
        expect(captured!.savedSegment.manualLengthM, 152.0);
      },
    );

    testWidgets(
      'NetworkLegendPill: раскрытая легенда показывает визуальные образцы линий прокладки и узлов',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: NetworkLegendPill(
                  mode: NetworkColorMode.material,
                  segmentsCount: 3,
                  onModeChanged: (_) {},
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Материал'));
        await tester.pumpAndSettle();

        expect(find.text('Рисунок линии (способ прокладки)'), findsOneWidget);
        expect(find.text('В земле (бесканальная)'), findsOneWidget);
        expect(find.text('В ж/б канале / тоннеле'), findsOneWidget);
        expect(find.text('Надземная (воздушка)'), findsOneWidget);
        expect(find.text('Транзит по подвалу'), findsOneWidget);
        expect(find.textContaining('Тепловая камера (ТК)'), findsOneWidget);
      },
    );

    testWidgets(
      'NetworkEditorOverlay (Mobile 375x812): геолокация строго НАД панелью без перекрытия и компактная 2-рядная вёрстка',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        int exitCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: NetworkEditorOverlay(
                state: const NetworkEditorState(
                  isActive: true,
                  tool: NetworkEditorTool.drawSegment,
                  aimMode: AimInputMode.centerCrosshair,
                  draftPoints: [LatLng(42.9800, 47.5000)],
                  aimCoordinate: LatLng(42.9807, 47.5000),
                ),
                floatingActionAbovePanel: const SizedBox(
                  key: ValueKey('test_geo_fab'),
                  width: 42,
                  height: 42,
                  child: Icon(Icons.near_me_rounded),
                ),
                onExit: () => exitCalls++,
                onSelectTool: (_) {},
                onToggleAimMode: () {},
                onToggleHideSchematicLines: () {},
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
            ),
          ),
        );
        await tester.pumpAndSettle();

        final geoRect = tester.getRect(find.byKey(const ValueKey('test_geo_fab')));
        final cardRect = tester.getRect(find.byKey(const ValueKey('editor_bottom_panel_card')));
        final exitRect = tester.getRect(find.byKey(const ValueKey('editor_exit_btn')));

        // Кнопка «Выйти» всегда закреплена справа в пределах экрана 375 px без скролла
        expect(exitRect.left, greaterThanOrEqualTo(0));
        expect(exitRect.right, lessThanOrEqualTo(375.0));
        await tester.tap(find.byKey(const ValueKey('editor_exit_btn')));
        expect(exitCalls, 1);

        // Кнопка геолокации строго ВЫШЕ карточки минимум на 7 px — ноль наложений!
        expect(geoRect.bottom, lessThanOrEqualTo(cardRect.top - 7.0));
        // Карточка компактная (не перекрывает пол-экрана на мобильном)
        expect(cardRect.height, lessThan(185.0));
        expect(find.textContaining('Точек: 1'), findsOneWidget);
      },
    );
  });
}
