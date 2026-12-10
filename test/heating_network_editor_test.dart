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
import 'package:teploservice_flutter/widgets/heating_network/network_node_sheet.dart';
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
  });
}
