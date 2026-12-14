import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/offline_identity.dart';
import 'package:teploservice_flutter/models/heating_network_models.dart';
import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/action_log_providers.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/providers/network_editor_controller.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/backups_screen.dart';
import 'package:teploservice_flutter/services/backup_service.dart';
import 'package:teploservice_flutter/services/chat_hidden_users_service.dart';
import 'package:teploservice_flutter/services/import_center_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/telemetry_service.dart';

class _Identity extends OfflineIdentityNotifier {
  void select({
    String server = 'one',
    int org = 1,
    int user = 1,
    bool legacy = false,
  }) {
    state = (
      folder: '${server}_${org}_$user',
      suffix: legacy ? '' : '_${server}_u$user',
      org: org,
      user: user,
    );
  }
}

class _Backups extends Fake implements BackupService {
  int requests = 0;

  @override
  Future<BackupList> list(int orgId) async => BackupList.fromJson({
    'organization_id': orgId,
    'organization': 'Офис ${++requests}',
  });
}

class _Import extends Fake implements ImportCenterService {
  final first = Completer<ImportOverviewStats>();
  int requests = 0;

  @override
  Future<ImportOverviewStats> getStatusOverview() => ++requests == 1
      ? first.future
      : Future.value(ImportOverviewStats(housesTotal: requests));
}

class _Network extends Fake implements SyncRepository {
  final saved = Completer<String>();

  @override
  Future<String> saveLocalNetworkMutation({
    List<NetworkNodeModel> upsertNodes = const [],
    List<PipeSegmentModel> upsertSegments = const [],
    List<String> deleteNodeUuids = const [],
    List<String> deleteSegmentUuids = const [],
    PipeSegmentModel? expectedSegment,
    NetworkNodeModel? expectedNode,
  }) => saved.future;
}

class _Socket extends Fake implements RealtimeService {
  final frames = StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetry => frames.stream;

  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetryAlert =>
      const Stream.empty();
}

class _Telemetry extends Fake implements TelemetryService {
  final update = Completer<BoilerTelemetryConfigModel>();
  int reads = 0;

  @override
  Future<BoilerTelemetryLatestModel?> getCachedLatest(
    int boilerHouseId,
  ) async => null;

  @override
  Future<List<TelemetryScenarioInfo>> fetchScenarios() async => [];

  @override
  Future<BoilerDigitalTwinModel> fetchDigitalTwin(int boilerHouseId) async =>
      BoilerDigitalTwinModel(
        boilerHouseId: boilerHouseId,
        boilerHouseAddress: 'Котельная ${++reads}',
        config: BoilerTelemetryConfigModel(boilerHouseId: boilerHouseId),
      );

  @override
  Future<BoilerTelemetryConfigModel> updateConfig(
    int boilerHouseId,
    Map<String, dynamic> updates, {
    String? ifUnmodifiedSince,
  }) => update.future;
}

void main() {
  late ProviderContainer app;
  late _Identity identity;
  late _Import imports;
  late _Network network;
  late _Socket socket;
  late _Telemetry telemetry;

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'chat_hidden_users_v1_1': '{"u:20":"До обновления"}',
    });
    imports = _Import();
    network = _Network();
    socket = _Socket();
    telemetry = _Telemetry();
    addTearDown(socket.frames.close);
    app = ProviderContainer(
      overrides: [
        offlineIdentityProvider.overrideWith(_Identity.new),
        isOfflineProvider.overrideWithValue(true),
        syncRepositoryProvider.overrideWithValue(network),
        backupServiceProvider.overrideWithValue(_Backups()),
        importCenterServiceProvider.overrideWithValue(imports),
        realtimeServiceProvider.overrideWithValue(socket),
        telemetryServiceProvider.overrideWithValue(telemetry),
      ],
    );
    addTearDown(app.dispose);
    identity = app.read(offlineIdentityProvider.notifier) as _Identity;
    identity.select();
  });

  test('фильтр журнала действий одинаков для эквивалентных параметров', () {
    ActionLogFilter filter([int offset = 0]) => ActionLogFilter(
      userId: 23,
      search: 'ГИС',
      dateFrom: DateTime.utc(2026, 11),
      offset: offset,
    );
    expect({filter(), filter(), filter(50)}, hasLength(2));
    expect(actionLogListProvider(filter()), actionLogListProvider(filter()));
  });

  test(
    'списки скрытых собеседников и профили импорта изолированы и переживают повторный вход',
    () async {
      Future<Map<String, String>> hidden() async {
        await app.read(chatHiddenUsersProvider.notifier).reload();
        return app.read(chatHiddenUsersProvider);
      }

      ImportPolicyStorage storage() => app.read(importPolicyStorageProvider);
      Future<void> empty() async {
        expect(app.read(chatHiddenUsersProvider), isEmpty);
        expect(await hidden(), isEmpty);
        expect(await storage().loadProfiles(), isEmpty);
      }

      await empty();
      await app
          .read(chatHiddenUsersProvider.notifier)
          .hideAuthor(authorKey: 'u:7', displayName: 'Собеседник');
      await storage().saveProfile(
        name: 'Профиль',
        scenarioTag: 'xls',
        policy: const ImportUpdatePolicy(),
      );
      identity.select(user: 12);
      await empty();
      identity.select(org: 3);
      await empty();
      identity.select(server: 'two');
      await empty();
      identity.clear();
      await empty();
      identity.select();
      expect(await hidden(), {'u:7': 'Собеседник'});
      expect((await storage().loadProfiles()).single.name, 'Профиль');
    },
  );

  test(
    'прежний список видит только известный владелец старой локальной базы',
    () async {
      identity.select(legacy: true);
      await app.read(chatHiddenUsersProvider.notifier).reload();
      expect(app.read(chatHiddenUsersProvider), {'u:20': 'До обновления'});
      final previous = app.read(chatHiddenUsersProvider.notifier).reload();
      identity.select(server: 'other');
      expect(app.read(chatHiddenUsersProvider), isEmpty);
      await previous;
      expect(app.read(chatHiddenUsersProvider), isEmpty);
    },
  );

  test(
    'одинаковый id организации на другом сервере вызывает повторную загрузку копий',
    () async {
      final provider = backupsProvider(9);
      final listener = app.listen(provider, (_, _) {});
      expect((await app.read(provider.future)).organization, 'Офис 1');
      identity.select(server: 'two');
      expect((await app.read(provider.future)).organization, 'Офис 2');
      listener.close();
      await app.pump();
      expect(app.exists(provider), isFalse);
    },
  );

  test('ответ предыдущего сотрудника не заменяет статистику импорта', () async {
    final listener = app.listen(importOverviewStatsProvider, (_, _) {});
    expect(imports.requests, 1);
    identity.select(user: 2);
    expect((await app.read(importOverviewStatsProvider.future)).housesTotal, 2);
    imports.first.complete(const ImportOverviewStats(housesTotal: 99));
    await app.pump();
    expect(app.read(importOverviewStatsProvider).requireValue.housesTotal, 2);
    listener.close();
    await app.pump();
    expect(app.exists(importOverviewStatsProvider), isFalse);
  });

  test(
    'после выхода не восстанавливаются история редактора и фильтр инцидентов',
    () async {
      const pipe = PipeSegmentModel(
        localUuid: 'trunk',
        startNodeLocalUuid: 'a',
        endNodeLocalUuid: 'b',
        coordinates: [LatLng(42.0, 47.5), LatLng(42.1, 47.5)],
        calculatedLengthM: 11100,
      );
      final editor = app.read(networkEditorProvider.notifier);
      editor.startEditVertices(pipe);
      editor.insertIntermediateVertex(0, const LatLng(42.05, 47.5));
      editor.beginInteractiveDrag();
      expect(app.read(networkEditorProvider).vertexUndoStack, isNotEmpty);
      final pending = editor.saveSegmentAndNodes(segment: pipe);
      app
          .read(incidentFilterProvider.notifier)
          .updateSearchQuery('Старый адрес');
      identity.clear();
      identity.select(user: 2);
      expect(app.read(incidentFilterProvider).searchQuery, isEmpty);
      final state = app.read(networkEditorProvider);
      expect(state.vertexUndoStack, isEmpty);
      expect(state.editingSegment, isNull);
      expect(state.isActive, isFalse);
      network.saved.complete('2026-12-14T00:00:00Z');
      await pending;
      expect(app.read(networkEditorProvider).lastSavedTemplate, isNull);
    },
  );

  test(
    'двойник сбрасывает показания, игнорирует старый ответ и закрывает подписку',
    () async {
      final provider = boilerDigitalTwinProvider(7);
      var loaded = Completer<void>();
      final listener = app.listen(provider, (_, next) {
        if (next.twin != null && !loaded.isCompleted) loaded.complete();
      });
      await loaded.future.timeout(const Duration(seconds: 2));
      expect(app.read(provider).twin?.boilerHouseAddress, 'Котельная 1');
      final pending = app.read(provider.notifier).updateConfig({});
      loaded = Completer<void>();
      identity.select(server: 'two');
      expect(app.read(provider).twin, isNull);
      await loaded.future.timeout(const Duration(seconds: 2));
      telemetry.update.completeError(StateError('Ошибка прежней сессии'));
      expect(await pending, isFalse);
      expect(app.read(provider).twin?.boilerHouseAddress, 'Котельная 2');
      expect(app.read(provider).errorMessage, isNull);
      listener.close();
      await app.pump();
      expect(socket.frames.hasListener, isFalse);
    },
  );
}
