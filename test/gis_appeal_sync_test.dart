import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/import_policy_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/import_center/import_center_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/data_sync_service.dart';
import 'package:teploservice_flutter/services/gis_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';
import 'package:teploservice_flutter/widgets/gis_appeal_sync.dart';

class _Replay extends Fake implements RealtimeTransport {
  @override
  bool replayActive = true;
}

class _Socket extends Fake implements RealtimeService {
  @override
  final _Replay transport = _Replay();
  @override
  bool isConnected = false;
}

class _Sync extends Fake implements DataSyncService {
  final calls = <Set<String>>[];
  @override
  Future<void> applyCommittedScopes(
    Set<String> scopes, {
    required bool recovery,
    Map<String, Set<String>> entityIds = const {},
    int? actionHead,
    bool gisAppealImport = false,
  }) async {
    if (scopes.contains('account')) expect(gisAppealImport, isTrue);
    if (recovery) calls.add(scopes);
  }
}

class _Harness {
  final sync = _Sync();
  final socket = _Socket();
  late WidgetRef ref;

  Future<GisAppealSync> open(
    WidgetTester tester, {
    Widget? child,
    Dio? dio,
    bool incident = true,
    bool account = true,
    bool offline = false,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (dio != null) dioProvider.overrideWithValue(dio),
          dataSyncServiceProvider.overrideWithValue(sync),
          realtimeServiceProvider.overrideWithValue(socket),
          isOfflineProvider.overrideWithValue(offline),
          permissionStateProvider.overrideWithBuild(
            (_, _) => PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.incidentRead: incident,
                PermissionKey.accountRead: account,
                PermissionKey.dataImport: true,
                PermissionKey.dataExport: true,
              },
            ),
          ),
        ],
        child: Consumer(
          builder: (_, widgetRef, _) {
            ref = widgetRef;
            return MaterialApp(home: child ?? const SizedBox());
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return GisAppealSync(ref);
  }
}

GisExportResult _export(int count) => GisExportResult(
  bytes: Uint8List(1),
  fileName: 'responses.xlsx',
  exported: count,
  skipped: 0,
  warnings: const [],
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final connected in [false, true]) {
    testWidgets('Импорт из центра загрузки, WebSocket подключён — $connected', (
      tester,
    ) async {
      final harness = _Harness()..socket.isConnected = connected;
      final dio = Dio();
      addTearDown(dio.close);
      var uploaded = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.path;
            if (path == '/gis/import/appeals') uploaded++;
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: switch (path) {
                  '/boiler-houses/' => [
                    {'id': 1, 'address': 'Котельная 1'},
                  ],
                  '/import/status-overview' => {'houses_total': 1},
                  '/gis/import/appeals' => {'created': 1, 'updated': 0},
                  _ => <String, dynamic>{},
                },
              ),
            );
          },
        ),
      );
      await harness.open(
        tester,
        dio: dio,
        child: ImportCenterScreen(
          initialScenario: ImportScenario.gisExtraTemplates,
          initialGisExtraKind: 'appeals',
          initialBoilerHouseId: 1,
          lockedSingleScenario: true,
          initialFiles: [
            UploadFile(name: 'gis-demo.xlsx', bytes: Uint8List(4)),
          ],
        ),
      );
      final button = find.text('Применить загрузку');
      await tester.scrollUntilVisible(
        button,
        100,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Загрузить'));
      await tester.pumpAndSettle();
      expect(uploaded, 1);
      expect(harness.sync.calls, [
        if (!connected) {'incident'},
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Без WS после выгрузки нужна только реальная отметка сервера', (
    tester,
  ) async {
    final h = _Harness();
    final sync = await h.open(tester);
    sync.afterExport(_export(1), marked: false);
    sync.afterExport(_export(0), marked: true);
    sync.afterImport(const ImportExecutionResult(dryRun: true, created: 1));
    sync.afterImport(const ImportExecutionResult(dryRun: false, skipped: 2));
    expect(h.sync.calls, isEmpty);
    sync.afterExport(_export(1), marked: true);
    h.socket.isConnected = true;
    sync.afterExport(_export(1), marked: true);
    expect(h.sync.calls, [
      {'incident'},
    ]);
  });

  const enriched = ImportExecutionResult(
    dryRun: false,
    updated: 1,
    raw: {'accounts_enriched': 1},
  );
  testWidgets('Открытый WS без активного v3 требует сверки после импорта', (tester) async {
    final h = _Harness();
    h.socket.isConnected = true;
    h.socket.transport.replayActive = false;
    final sync = await h.open(tester);
    sync.afterImport(enriched);
    expect(h.sync.calls, [
      {'incident', 'account'},
    ]);
  });
  for (final readIncidents in [true, false]) {
    testWidgets(
      'Соблюдение прав после обогащения ЛС, incident.read=$readIncidents',
      (tester) async {
        final h = _Harness();
        final sync = await h.open(
          tester,
          incident: readIncidents,
          account: !readIncidents,
        );
        sync.afterImport(enriched);
        expect(h.sync.calls, [
          {if (readIncidents) 'incident' else 'account'},
        ]);
      },
    );
  }

  testWidgets('После смены организации и повторного входа ответ устарел', (
    tester,
  ) async {
    final h = _Harness();
    final sync = await h.open(tester);
    final org = h.ref.read(currentOrganizationProvider.notifier);
    org.set(10);
    sync.afterImport(enriched);
    org.set(null);
    await TenantService.clear();
    sync.afterExport(_export(1), marked: true);
    expect(h.sync.calls, isEmpty);
  });

  testWidgets('Без сети не запрашиваем журнал повторно', (tester) async {
    final h = _Harness();
    final sync = await h.open(tester, offline: true);
    sync.afterImport(enriched);
    sync.afterExport(_export(1), marked: true);
    expect(h.sync.calls, isEmpty);
  });
}
