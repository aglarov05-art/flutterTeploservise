import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/heating_network_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/widgets/heating_network/network_node_sheet.dart';
import 'package:teploservice_flutter/widgets/heating_network/pipe_segment_sheet.dart';

class _Local extends Fake implements SyncRepository {
  final bool unavailable;
  _Local(this.unavailable);
  @override
  Future<List<PipeInspectionModel>> getPipeInspectionsLocal({
    int? pipeSegmentId,
    String? pipeSegmentLocalUuid,
  }) async {
    if (unavailable) throw StateError('unavailable');
    return [];
  }
}

class _Network extends Fake implements HeatingNetworkService {
  bool fail = false;
  bool missing = false;
  int loads = 0;
  int inspections = 0;
  void check() {
    if (fail) throw TimeoutException('test');
  }

  @override
  Future<List<HeatingNetworkPhotoModel>> listNodePhotos(
    int nodeId, {
    NetworkDocumentType? documentType,
  }) async {
    check();
    return [];
  }

  @override
  Future<List<HeatingNetworkPhotoModel>> listSegmentPhotos(
    int segmentId,
  ) async {
    check();
    return [];
  }

  @override
  Future<NetworkLoadsAnalyticsModel> getNetworkHeatLoads({
    int? boilerHouseId,
    bool onlyBottlenecks = false,
  }) async {
    loads++;
    check();
    return NetworkLoadsAnalyticsModel(
      segments: [
        SegmentHeatLoadModel(
          segmentId: missing ? 2 : 1,
          localUuid: 'section',
          totalLoadGcalH: 1.75,
        ),
      ],
    );
  }

  @override
  Future<List<PipeInspectionModel>> listSegmentInspections(
    int segmentId, {
    String segmentLocalUuid = '',
  }) async {
    inspections++;
    check();
    return [];
  }

  @override
  Future<({int count, List<Map<String, dynamic>> items})>
  getSegmentIncidentsHistory(int segmentId, {int years = 3}) async {
    check();
    return (
      count: 1,
      items: [
        {'id': 22, 'title': 'Учебное событие', 'status': 'closed'},
      ],
    );
  }
}

const _segment = PipeSegmentSheet(
  canWrite: false,
  segment: PipeSegmentModel(
    backendId: 1,
    localUuid: 'section',
    name: 'Участок А',
    startNodeLocalUuid: 'a',
    endNodeLocalUuid: 'b',
    coordinates: [LatLng(42.9, 47.4), LatLng(42.91, 47.41)],
    calculatedLengthM: 105,
    incidentsCount3y: 1,
  ),
);
const _node = NetworkNodeSheet(
  canWrite: true,
  node: NetworkNodeModel(
    backendId: 10,
    localUuid: 'point',
    name: 'Узел А',
    nodeType: NetworkNodeType.junction,
    latitude: 42.9,
    longitude: 47.4,
  ),
);

Future<ProviderContainer> _open(
  WidgetTester t,
  _Network service, {
  Widget sheet = _segment,
  bool offline = false,
  bool cacheFailed = false,
}) async {
  t.view.physicalSize = const Size(1024, 1800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        heatingNetworkServiceProvider.overrideWithValue(service),
        isOfflineProvider.overrideWithValue(offline),
        syncRepositoryProvider.overrideWithValue(_Local(cacheFailed)),
      ],
      child: MaterialApp(home: Scaffold(body: sheet)),
    ),
  );
  await t.pumpAndSettle();
  return ProviderScope.containerOf(
    t.element(find.byType(sheet.runtimeType)),
    listen: false,
  );
}

Future<void> _reach(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(
    f,
    280,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 20,
  );
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  testWidgets(
    'Нагрузка участка не должна оставаться после исчезновения строки в сводке',
    (t) async {
      final api = _Network();
      final c = await _open(t, api);
      expect(find.textContaining('1.750 Гкал/ч'), findsOneWidget);
      api.missing = true;
      c
          .read(realtimeEventBusProvider)
          .publish(
            RealtimeDomainEvent(
              entityType: 'saved_location',
              action: RealtimeAction.update,
              rawAction: 'update',
              entityId: '7',
              entityIdInt: 7,
              receivedAt: DateTime.now(),
            ),
          );
      await t.pump();
      await t.pumpAndSettle();
      expect(api.loads, 2);
      expect(find.byKey(const Key('segment_heat_load_card')), findsNothing);
      expect(
        find.textContaining('Для этого участка нет данных о нагрузке'),
        findsOneWidget,
      );
    },
  );
  testWidgets('Сбой нагрузки и истории на участке, затем независимые повторы', (
    t,
  ) async {
    final api = _Network()..fail = true;
    await _open(t, api);
    await _tap(t, find.textContaining('Порывов за 3 года'));
    expect(find.textContaining('Не удалось загрузить историю'), findsOneWidget);
    api.fail = false;
    await _tap(t, find.byKey(const Key('segment_history_retry')));
    expect(find.textContaining('Учебное событие'), findsOneWidget);
    await _tap(t, find.byKey(const Key('segment_load_retry')));
    expect(find.textContaining('1.750 Гкал/ч'), findsOneWidget);
  });

  testWidgets('Проверки и фотографии — ошибка отличается от пустого журнала', (
    t,
  ) async {
    final api = _Network()..fail = true;
    await _open(t, api, cacheFailed: true);
    final passport = find.textContaining('Расширенный паспорт,');
    await _reach(t, passport);
    await _tap(t, passport);
    await _reach(t, find.byKey(const Key('segment_inspections_section')));
    expect(find.text('Записей опрессовок и шурфовок пока нет'), findsNothing);
    expect(find.textContaining('Фото шурфов и вскрытий (0)'), findsNothing);
    api.fail = false;
    await _tap(t, find.byKey(const Key('segment_inspections_retry')));
    expect(find.text('Записей опрессовок и шурфовок пока нет'), findsOneWidget);
    await _tap(t, find.byKey(const Key('segment_photos_retry')));
    expect(find.text('Фото шурфов и вскрытий (0)'), findsOneWidget);
  });

  testWidgets(
    'Офлайн — пустая локальная копия не подтверждает отсутствие проверок',
    (t) async {
      final api = _Network();
      await _open(t, api, offline: true);
      await _reach(t, find.byKey(const Key('segment_inspections_section')));
      expect(find.text('Записей опрессовок и шурфовок пока нет'), findsNothing);
      expect(
        find.textContaining('На устройстве нет сохранённых проверок'),
        findsOneWidget,
      );
      expect(api.inspections, 0);
      expect(api.loads, 0);
    },
  );

  testWidgets(
    'Акты и фото узла при ошибке не считаются отсутствующими, правка сохраняется',
    (t) async {
      final api = _Network()..fail = true;
      await _open(t, api, sheet: _node);
      final field = find.byKey(const Key('node_balance_boundary_field'));
      await _reach(t, field);
      await t.enterText(field, 'Черновик');
      await t.pumpAndSettle();
      expect(find.textContaining('Акт разграничения (0)'), findsNothing);
      expect(find.textContaining('Фото камеры / узла (0)'), findsNothing);
      api.fail = false;
      await _tap(t, find.byKey(const Key('node_documents_retry')));
      expect(t.widget<TextField>(field).controller!.text, 'Черновик');
      expect(find.textContaining('Акт разграничения (0)'), findsOneWidget);
      expect(find.text('Фото камеры / узла (0)'), findsOneWidget);
    },
  );
}
