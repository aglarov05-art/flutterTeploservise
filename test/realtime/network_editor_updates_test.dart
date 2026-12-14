import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/network_editor_controller.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';

void main() {
  late ProviderContainer client;
  late SyncRepository repo;
  late NetworkEditorController editor;
  NetworkEditorState state() => client.read(networkEditorProvider);
  const saved = PipeSegmentModel(
    backendId: 17,
    localUuid: 'trunk',
    startNodeLocalUuid: 'a',
    endNodeLocalUuid: 'b',
    coordinates: [LatLng(42.980, 47.50), LatLng(42.981, 47.50)],
    calculatedLengthM: 111,
    dnSupplyMm: 75,
    updatedAt: '2026-12-13T12:00:00.100000Z',
  );
  const later = '2026-12-13T12:00:00.200000Z';
  const proposed = LatLng(42.9805, 47.5001);

  setUp(() async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    repo = SyncRepository(db);
    await repo.upsertSingleServerPipeSegment(saved);
    client = ProviderContainer(
      overrides: [
        syncRepositoryProvider.overrideWithValue(repo),
        isOfflineProvider.overrideWithValue(true),
      ],
    );
    addTearDown(client.dispose);
    editor = client.read(networkEditorProvider.notifier);
  });

  test(
    'Открытый черновик сохраняет вершины и получает новый диаметр из Drift',
    () async {
      editor.startEditVertices(saved);
      editor.insertIntermediateVertex(0, proposed);
      await repo.upsertSingleServerPipeSegment(
        saved.copyWith(dnSupplyMm: 100, updatedAt: later),
      );
      final refreshed = client.read(realtimeEventBusProvider);
      final changed = Completer<void>();
      client.listen(networkEditorProvider, (_, value) {
        if (value.editingSegment?.dnSupplyMm == 100 && !changed.isCompleted) {
          changed.complete();
        }
      });
      refreshed.publish(
        RealtimeDomainEvent(
          entityType: 'pipe_segment',
          action: RealtimeAction.update,
          rawAction: 'update',
          receivedAt: DateTime.now(),
        ),
      );
      await changed.future.timeout(const Duration(seconds: 3));
      expect(state().editingVertices[1], proposed);
      final result = await editor.commitEditedVertices();
      expect(result?.dnSupplyMm, 100);
      expect(
        (await repo.activeSegment(saved.localUuid))?.coordinates[1],
        proposed,
      );
    },
  );

  test('Опоздавший кадр не позволяет вернуть удалённый участок', () async {
    editor.startEditVertices(saved);
    editor.insertIntermediateVertex(0, proposed);
    await repo.deleteServerPipeSegmentById(17);
    expect(await editor.commitEditedVertices(), isNull);
    expect(state().editingVertices[1], proposed);
    expect(state().errorMessage, contains('удалён'));
    expect(await repo.getActivePipeSegments(), isEmpty);
    expect(await repo.hasPendingHeatingNetworkBatch(), isFalse);
  });

  test('Ножницы не разрезают чужую новую трассу по старым точкам', () async {
    editor.startScissors(saved);
    expect(editor.addScissorsCutPoint(proposed), isTrue);
    final other = saved.copyWith(
      coordinates: [
        saved.coordinates.first,
        const LatLng(42.9805, 47.499),
        saved.coordinates.last,
      ],
      updatedAt: later,
    );
    await repo.upsertSingleServerPipeSegment(other);
    expect(await editor.executeScissorsSplit(), isNull);
    expect(state().scissorsCuts, hasLength(1));
    expect(state().errorMessage, contains('Трасса изменилась'));
    expect(
      (await repo.getActivePipeSegments()).single.coordinates,
      other.coordinates,
    );
    expect(await repo.hasPendingHeatingNetworkBatch(), isFalse);
  });
}
