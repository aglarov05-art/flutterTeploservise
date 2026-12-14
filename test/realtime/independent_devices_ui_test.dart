import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/screens/meters/meter_detail_screen.dart';
import 'package:teploservice_flutter/screens/boiler_houses_comparison_screen.dart';
import 'package:teploservice_flutter/screens/reports/report_fetchers.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/telemetry_service.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/providers/meter_providers.dart';
import 'package:teploservice_flutter/services/equipment_service.dart';
import 'package:teploservice_flutter/screens/meters/meter_bulk_readings_screen.dart';
import 'package:teploservice_flutter/models/meter_models.dart';
import 'package:teploservice_flutter/widgets/meters/meter_form_sheet.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_operation_panel.dart';
import 'package:teploservice_flutter/utils/realtime_list_patcher.dart';
import 'package:teploservice_flutter/widgets/live_conflict_guard.dart';

class _CashierPermissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.meterRead: true,
      PermissionKey.meterReadings: true,
      PermissionKey.accountCreate: true,
    },
  );
}

class _ComparisonSocket extends Fake implements RealtimeService {
  final states = StreamController<bool>.broadcast();
  final frames = StreamController<Map<String, dynamic>>.broadcast();

  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => states.stream;
  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetry => frames.stream;
  @override
  Stream<Map<String, dynamic>> get onBoilerTelemetryAlert =>
      const Stream.empty();
}

class _ComparisonApi extends Fake implements TelemetryService {
  int calls = 0;
  @override
  Future<List<BoilerHouseComparisonItemModel>> fetchComparison() async {
    ++calls;
    return const [];
  }
}

class _Report with ReportFetchers {
  @override
  String get periodFrom => '2026-11-01';
  @override
  String get periodTo => '2026-12-01';
  @override
  int? get selectedLocationId => null;
  @override
  int get topN => 10;
  @override
  double get debtThreshold => 0;
  @override
  final Map<String, dynamic> reportResult = {};
}

class _MeterApi implements HttpClientAdapter {
  int sheets = 0;
  int passports = 0;
  int audits = 0;
  Completer<void>? holdAudit;
  String t1 = '120';
  String t2 = '40';
  String brand = 'Лидер';
  String serial = 'A11';
  int version = 1;

  Map<String, dynamic> get meter => {
    'id': 11,
    'serial_number': serial,
    'brand': brand,
    'model': 'Два тарифа',
    'meter_kind': 'individual',
    'location_id': 1,
    'tariff_count': 2,
    'updated_at': '2026-12-01T15:00:0${version}Z',
    'resources': [
      {'id': 15, 'resource': 'electricity', 'unit_code': '245'},
    ],
  };

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    Object result = const [];
    if (options.path == '/locations/') {
      result = [
        {'id': 1, 'name': 'Дом 1'},
      ];
    } else if (options.path == '/meters/11') {
      passports++;
      result = meter;
    } else if (options.path == '/action-logs/') {
      audits++;
      await holdAudit?.future;
    } else if (options.path == '/meters/bulk-sheet') {
      sheets++;
      result = {
        'location_id': 1,
        'location_name': 'Дом 1',
        'period': options.queryParameters['period'],
        'scope': 'ipu',
        'rows_count': 1,
        'rows': [
          {
            ...meter,
            'meter_id': 11,
            'meter_resource_id': 15,
            'resource': 'electricity',
            'unit_code': '245',
            'current': {
              'id': 23,
              'meter_id': 11,
              'meter_resource_id': 15,
              'reading_date': '2026-12-01',
              'value_t1': t1,
              'value_t2': t2,
            },
          },
        ],
        'balance': [],
      };
    }
    return ResponseBody.fromString(
      jsonEncode(result),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Documents implements HttpClientAdapter {
  int count = 0;
  int previews = 0;
  final release = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.path;
    Object response = const [];
    if (path.endsWith('/details')) {
      final version = ++count;
      if (version > 1) await release.future;
      response = {
        ..._sampleCashierDetails(),
        'updated_at': '2026-10-01T12:00:0${version}Z',
      };
    } else if (path.endsWith('/operations')) {
      response = {'doc_id': 77, 'operations': const []};
    } else if (path.endsWith('/preview-operation')) {
      previews++;
      response = {
        'operation': 'pay_smart',
        'doc_id': 77,
        'can_apply': true,
        'services_diff': const [],
        'totals_diff': {},
      };
    }
    return ResponseBody.fromString(
      jsonEncode(response),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _sampleCashierDetails() => {
  'id': 77,
  'account_id': 12,
  'account_number': '0077-1',
  'location_id': 10,
  'fio': 'Петров Пётр Петрович',
  'address': 'ул. Советская, д. 10, кв. 4',
  'period_date': '2026-10-01',
  'gis_pd_type': 'Текущий',
  'document_status': 'debt',
  'is_latest_period': true,
  'latest_doc_id': 77,
  'latest_period_date': '2026-10-01',
  'penalties_summary': {'count': 0, 'total': 0.0, 'items': const []},
  'undo_available': false,
  'redo_available': false,
  'services': [
    {
      'key': 'heating',
      'label': 'Отопление',
      'debt_start': 500.0,
      'charged': 1000.0,
      'paid': 0.0,
      'recalc': 0.0,
      'debt_end': 1500.0,
      'is_extra': false,
    },
  ],
  'totals': {
    'debt_start': 500.0,
    'charged': 1000.0,
    'paid': 0.0,
    'recalc': 0.0,
    'debt_end': 1500.0,
  },
  'advance': {'available': 0.0, 'applied_now': 0.0},
  'period_history': [
    {
      'id': 77,
      'period_date': '2026-10-01',
      'charged': 1000.0,
      'paid': 0.0,
      'recalc': 0.0,
      'prev_balance': 500.0,
      'balance': 1500.0,
      'computed_balance': 1500.0,
      'is_debt': true,
      'is_overpayment': false,
      'is_current': true,
      'is_first': true,
    },
  ],
  'ledger': const [],
};

RealtimeDomainEvent event(
  String type,
  Object id,
  String action, [
  Map<String, dynamic> args = const {},
]) => RealtimeDomainEvent.fromActionMap({
  'entity_type': type,
  'entity_id': id,
  'action_type': action,
  ...args,
});

void main() {
  test(
    'Снятие выделения удаленных строк сохраняет ссылку массового действия',
    () {
      final selected = {1, 2, 4};
      RealtimeListPatcher.pruneSelection<int, int>(selected, [
        2,
        3,
        4,
      ], (i) => i);
      expect(selected, {2, 4});
    },
  );

  test('Пакет показаний различает ID показания, ПУ и лицевого счета', () {
    final e = event('meter_value', 0, 'batch_upsert', {
      'affected_ids': [204],
      'changes': {
        'affected_meter_ids': [17],
        'affected_account_ids': [42],
      },
    });
    expect(affectsMeter(e, 17), isTrue);
    expect(affectsMeter(e, 204), isFalse);
    expect(affectsMeterAccount(e, 42), isTrue);
    expect(affectsMeterAccount(e, 17), isFalse);
  });

  test(
    'Обновление соседних полей сохраняет черновик и не снимает конфликт',
    () async {
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);
      final fields = <String, dynamic>{
        'name': 'Дом',
        'floors': 1,
        'notes': 'А',
      };
      final ctrl = LiveConflictController(
        entityType: 'saved_location',
        entityId: 7,
        readCurrentValues: () => Map.of(fields),
        onSilentPatchCleanField: (key, value) => fields[key] = value,
        onAcceptServerData: fields.addAll,
      )..attach(bus);
      addTearDown(ctrl.dispose);
      fields.addAll({'name': 'Мой дом', 'notes': 'Б'});
      ctrl.markDirty('name');
      ctrl.markDirty('notes');
      void update(Map<String, dynamic> data) => bus.publish(
        event('saved_location', 7, 'update', {
          'entity_data': {'id': 7, ...data},
        }),
      );
      update({'name': 'Дом', 'floors': 2, 'notes': 'А'});
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.hasConflict, isFalse);
      expect(fields['floors'], 2);
      update({'name': 'Новый дом'});
      update({'floors': 3});
      bus.publish(
        event('account', 7, 'delete', {
          'affected_scopes': ['saved_location'],
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.isDeletedRemotely, isFalse);
      expect(ctrl.conflictingFields, {'name': 'Новый дом'});
      ctrl.acceptServerValues();
      expect(fields, {'name': 'Новый дом', 'floors': 3, 'notes': 'Б'});
    },
  );

  test('Страница не расширяется при изменении отсутствующей строки', () {
    const ids = {1, 2, 3};
    RealtimeDomainEvent change(int id) => event('account', id, 'update', {
      'entity_data': {'id': id},
    });
    expect(RealtimeListPatcher.canPatchWindow(change(2), ids), isTrue);
    expect(RealtimeListPatcher.canPatchWindow(change(4), ids), isFalse);
    expect(
      RealtimeListPatcher.canPatchWindow(
        event('account', 2, 'delete', {
          'affected_ids': [3, 4],
        }),
        ids,
      ),
      isFalse,
    );
  });

  test('Перенос оборудования меняет обе котельные и затронутый агрегат', () {
    final change = event('boiler_equipment_unit', 3, 'update', {
      'changes': {
        'affected_boiler_house_ids': [1, 2],
      },
      'entity_data': {'id': 3, 'boiler_house_id': 2},
    });
    expect(affectsBoilerHouse(change, 1), isTrue);
    expect(affectsBoilerHouse(change, 2), isTrue);
    expect(affectsBoilerHouse(change, 3), isFalse);
    final photo = event('equipment_document', 5, 'delete', {
      'parent_type': 'boiler_equipment_unit',
      'parent_id': 3,
    });
    expect(affectsEquipmentUnit(photo, 3, 2), isTrue);
    expect(affectsEquipmentUnit(photo, 5, 2), isFalse);
  });

  Future<void> emit(
    WidgetTester tester,
    RealtimeEventBus bus,
    RealtimeDomainEvent e,
  ) async {
    bus.publish(e);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  }

  Future<void> openMeter(
    WidgetTester tester,
    RealtimeEventBus bus,
    _MeterApi api,
    Widget child,
  ) async {
    tester.view.physicalSize = const Size(1240, 980);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(bus.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(Dio()..httpClientAdapter = api),
          permissionStateProvider.overrideWith(_CashierPermissions.new),
          realtimeEventBusProvider.overrideWithValue(bus),
        ],
        child: MaterialApp(home: Scaffold(body: child)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('ПУ виден до журнала, соседний прибор не вызывает запрос', (
    tester,
  ) async {
    final bus = RealtimeEventBus();
    final audit = Completer<void>();
    final api = _MeterApi()..holdAudit = audit;
    await openMeter(tester, bus, api, const MeterDetailScreen(meterId: 11));
    expect(api.audits, 1);
    expect(find.text('ПУ № A11'), findsOneWidget);
    await emit(
      tester,
      bus,
      event('meter', 22, 'reload', {
        'affected_ids': [22],
        'changes': {'point_reload': true},
      }),
    );
    await emit(
      tester,
      bus,
      event('meter_value', 11, 'reload', {
        'affected_ids': [11],
        'changes': {
          'point_reload': true,
          'affected_meter_ids': [22],
        },
      }),
    );
    expect(api.passports, 1);
    api.serial = 'Новая версия';
    await emit(
      tester,
      bus,
      event('meter_value', 23, 'reload', {
        'affected_ids': [23],
        'changes': {
          'point_reload': true,
          'affected_meter_ids': [11],
        },
      }),
    );
    expect(api.passports, 2);
    expect(find.text('ПУ № Новая версия'), findsOneWidget);
    bus.publish(event('meter', 11, 'delete'));
    await emit(
      tester,
      bus,
      event('meter_value', 23, 'delete', {
        'parent_type': 'meter',
        'parent_id': 11,
      }),
    );
    audit.complete();
    await tester.pumpAndSettle();
    expect(api.passports, 2);
    expect(find.text('ПУ № Новая версия'), findsNothing);
    expect(find.text('Прибор удалён на другом устройстве'), findsOneWidget);
  });

  testWidgets('Сравнение идёт по кадрам, после обрыва и возврата из карточки', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1240, 980);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final socket = _ComparisonSocket();
    final api = _ComparisonApi();
    final bus = RealtimeEventBus();
    addTearDown(socket.states.close);
    addTearDown(socket.frames.close);
    addTearDown(bus.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          realtimeEventBusProvider.overrideWithValue(bus),
          telemetryServiceProvider.overrideWithValue(api),
          realtimeServiceProvider.overrideWithValue(socket),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          home: const BoilerHousesComparisonScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 15));
    await tester.pump(Duration.zero);
    expect(api.calls, 1);
    socket.frames.add({});
    socket.frames.add({});
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(api.calls, 2);

    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold()),
    );
    await tester.pumpAndSettle();
    await emit(tester, bus, event('telemetry_config', 2, 'reload'));
    expect(api.calls, 2);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(api.calls, 3);

    socket.states.add(false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(Duration.zero);
    expect(api.calls, 4);
    socket.states.add(true);
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump(const Duration(seconds: 15));
    expect(api.calls, 5);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'Параллельные секции отчёта делят общий источник даже в обратном порядке',
    () async {
      final report = _Report();
      final dio = Dio();
      final requests = <String>[];
      final firstWave = Completer<void>();
      final release = Completer<void>();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            final route = options.path.split('/').last;
            requests.add(route);
            if (requests.length == 4) firstWave.complete();
            await release.future;
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                data: route == 'collection-summary'
                    ? <String, dynamic>{}
                    : <dynamic>[],
              ),
            );
          },
        ),
      );
      const sections = [
        'recalc_analysis',
        'collection_summary',
        'payment_trend',
        'best_payers',
        'top_debtors',
        'by_services',
        'monthly_dynamics',
        'summary',
      ];
      final result = report.fetchSectionBatch(
        dio,
        sections,
        isCurrent: () => true,
      );
      await firstWave.future.timeout(const Duration(seconds: 2));
      expect(requests, hasLength(4));
      release.complete();
      await result;
      expect(
        requests,
        unorderedEquals([
          'by-services',
          'collection-summary',
          'monthly-dynamics',
          'best-payers',
          'debtors',
        ]),
      );
      expect(report.reportResult.keys, unorderedEquals(sections));
    },
  );

  testWidgets('Изменения одного такта видны в ведомости до записи в Drift', (
    tester,
  ) async {
    final bus = RealtimeEventBus();
    final api = _MeterApi();
    await openMeter(
      tester,
      bus,
      api,
      const MeterBulkReadingsScreen(initialLocationId: 1),
    );
    final changes = [
      event('meter', 11, 'reload'),
      event('meter_value', 0, 'reload'),
    ];
    api.t1 = '128';
    changes.forEach(bus.publishForRemoteReaders);
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(api.sheets, 2);
    final input = find.byKey(const Key('bulk_input_t1_15'));
    expect(tester.widget<TextField>(input).controller?.text, '128');
    for (final change in changes) {
      bus.publish(change, includeRemoteReaders: false);
    }
    await tester.pump();
    await tester.pump(Duration.zero);
    expect(api.sheets, 2);
  });

  testWidgets('Непрерывная серия обновлений не ждёт паузы между кадрами', (
    tester,
  ) async {
    final bus = RealtimeEventBus();
    addTearDown(bus.dispose);
    final batches = <List<RealtimeDomainEvent>>[];
    final subscription = bus
        .onEntitiesCoalesced(const {'payment_document', 'cashier_operation'})
        .listen(batches.add);
    addTearDown(subscription.cancel);
    for (var tick = 1; tick <= 5; tick++) {
      bus.publish(event('payment_document', tick, 'update'));
      bus.publish(event('cashier_operation', tick, 'create'));
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(batches.length, tick);
      expect(batches.last.map((e) => e.entityIdInt), [tick, tick]);
    }
  });

  testWidgets('Ведомость сохраняет фокус и различает пересечение по Т1 и Т2', (
    tester,
  ) async {
    final bus = RealtimeEventBus();
    final api = _MeterApi();
    await openMeter(
      tester,
      bus,
      api,
      const MeterBulkReadingsScreen(initialLocationId: 1),
    );
    final first = find.byKey(const Key('bulk_input_t1_15'));
    final second = find.byKey(const Key('bulk_input_t2_15'));
    final field = tester.widget<TextField>(second);
    await tester.enterText(second, '56');
    await tester.pump();
    RealtimeDomainEvent batch(int location) =>
        event('meter_value', 0, 'batch_upsert', {
          'affected_ids': [23],
          'changes': {
            'affected_meter_ids': [11],
            'affected_location_ids': [location],
          },
        });
    await emit(tester, bus, batch(8));
    expect(api.sheets, 1);
    api.t1 = '125';
    await emit(tester, bus, batch(1));
    expect(tester.widget<TextField>(first).controller?.text, '125');
    expect(field.controller?.text, '56');
    expect(field.focusNode?.hasFocus, isTrue);
    expect(find.text('Принять с сервера'), findsNothing);
    api.t2 = '52';
    await emit(tester, bus, batch(1));
    expect(field.controller?.text, '56');
    expect(find.text('Принять с сервера'), findsOneWidget);
    await tester.tap(find.text('Принять с сервера'));
    await tester.pump();
    expect(field.controller?.text, '52');
  });

  testWidgets(
    'Форма ПУ обновляет серийный номер без потери своего изменения марки',
    (tester) async {
      final bus = RealtimeEventBus();
      final api = _MeterApi();
      await openMeter(
        tester,
        bus,
        api,
        MeterFormSheet(existing: MeterModel.fromJson(api.meter)),
      );
      final brand = find.widgetWithText(TextField, 'Лидер');
      await tester.enterText(brand, 'Моя марка');
      api.serial = 'A12';
      api.version++;
      await emit(tester, bus, event('meter', 11, 'update'));
      expect(find.text('A12'), findsOneWidget);
      expect(find.text('Моя марка'), findsOneWidget);
      expect(find.text('Принять с сервера'), findsNothing);
      api.brand = 'Новая марка';
      api.version++;
      await emit(tester, bus, event('meter', 0, 'reload'));
      expect(find.text('Принять с сервера'), findsOneWidget);
      await tester.tap(find.text('Принять с сервера'));
      await tester.pump();
      expect(find.text('Новая марка'), findsOneWidget);
    },
  );

  testWidgets(
    'Мобильная касса пересчитывает открытую панель, сохраняет сумму и закрывает удалённый ПД',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final adapter = _Documents();
      final dio = Dio()..httpClientAdapter = adapter;
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            dioProvider.overrideWithValue(dio),
            realtimeEventBusProvider.overrideWithValue(bus),
            isOfflineProvider.overrideWithValue(false),
            outboxActorScopeProvider.overrideWithValue(
              const OutboxActorScope(organizationId: 1, userId: 1),
            ),
            outboxSyncActivityProvider.overrideWith(
              (_) => const Stream<OutboxSyncActivity>.empty(),
            ),
            permissionStateProvider.overrideWith(_CashierPermissions.new),
          ],
          child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Принять оплату'));
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('cashier_smart_amount_field'));
      await tester.enterText(field, '1234');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      CashierOperationPanel panel() => tester.widget<CashierOperationPanel>(
        find.byType(CashierOperationPanel),
      );
      expect(panel().details.updatedAt, '2026-10-01T12:00:01Z');
      final oldPreviews = adapter.previews;
      bus.publish(event('payment_document', 77, 'update'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(panel().refreshRequired, isTrue);
      adapter.release.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(panel().refreshRequired, isFalse);
      expect(panel().details.updatedAt, '2026-10-01T12:00:02Z');
      expect(tester.widget<TextField>(field).controller?.text, '1234');
      expect(adapter.previews, greaterThan(oldPreviews));
      bus.publish(event('payment_document', 77, 'delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.byType(CashierOperationPanel), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    },
  );
}
