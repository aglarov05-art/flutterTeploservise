import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/meter_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/meters/meter_bulk_readings_screen.dart';
import 'package:teploservice_flutter/screens/meters/meter_detail_screen.dart';
import 'package:teploservice_flutter/screens/meters/meters_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';
import 'package:teploservice_flutter/widgets/meters/meter_form_sheet.dart';
import 'package:teploservice_flutter/widgets/meters/meter_gis_exchange_sheet.dart';

class _StubPermNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _StubPermNotifier(this._snap);
  @override
  PermissionSnapshot build() => _snap;
}

class _CallRecord {
  final String method;
  final String path;
  final Map<String, dynamic> query;
  final Map<String, dynamic> headers;
  final dynamic data;

  _CallRecord({
    required this.method,
    required this.path,
    required this.query,
    required this.headers,
    required this.data,
  });
}

class _MockAdapter implements HttpClientAdapter {
  final Map<String, dynamic Function(RequestOptions)> jsonHandlers = {};
  final Map<String, Future<ResponseBody> Function(RequestOptions)> rawHandlers =
      {};
  final List<_CallRecord> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(_CallRecord(
      method: options.method,
      path: options.path,
      query: Map<String, dynamic>.from(options.queryParameters),
      headers: Map<String, dynamic>.from(options.headers),
      data: options.data,
    ));

    final key = '${options.method} ${options.path}';
    final raw = rawHandlers[key];
    if (raw != null) return raw(options);

    final handler = jsonHandlers[key];
    if (handler == null) {
      return ResponseBody.fromString(
        jsonEncode({'detail': 'Not found: $key'}),
        404,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode(handler(options)),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _meterJson({
  required int id,
  required String serial,
  String kind = 'individual',
  String resource = 'cold_water',
  String verificationStatus = 'ok',
  int? daysLeft = 180,
  String? gisNumber = 'GIS-100',
  String gisSyncStatus = 'accepted',
  bool gisLocked = false,
  String? latestT1 = '100',
}) =>
    {
      'id': id,
      'organization_id': 1,
      'meter_kind': kind,
      'meter_kind_label': MeterUiHelper.meterKindLabel(kind),
      'location_id': 10,
      'location_name': 'ул. Мира, д. 1',
      'serial_number': serial,
      'brand': 'Бетар',
      'model': 'СГВ-15',
      'gis_meter_number': gisNumber,
      'has_gis_number': gisNumber != null,
      'status': 'active',
      'tariff_count': 1,
      'digit_capacity': 5,
      'verification_status': verificationStatus,
      'days_until_verification': daysLeft,
      'next_verification_date': '2027-06-01',
      'gis_sync_status': gisSyncStatus,
      'gis_readings_locked': gisLocked,
      'gis_archive_pending': false,
      'resources': [
        {
          'id': id * 10,
          'resource': resource,
          'resource_label': MeterUiHelper.resourceLabel(resource),
          'unit_code': resource == 'electricity' ? '245' : '113',
          'effective_unit_code': resource == 'electricity' ? '245' : '113',
          'effective_unit_label':
              resource == 'electricity' ? 'Киловатт-час' : 'Кубический метр',
          'is_primary': true,
          'sort_order': 0,
          'base_value_t1': '50',
          'latest_value': latestT1 == null
              ? null
              : {
                  'id': id * 100,
                  'meter_id': id,
                  'meter_resource_id': id * 10,
                  'resource': resource,
                  'period': '2026-10-01',
                  'reading_date': '2026-10-20',
                  'reading_type': 'current',
                  'value_t1': latestT1,
                  'delta_t1': '12',
                  'source': 'cashier',
                  'status': 'active',
                },
        },
      ],
      'accounts': kind == 'collective'
          ? const []
          : [
              {
                'id': 1,
                'account_id': 12,
                'is_primary': true,
                'account_number': '0012-1',
                'apartment': '4',
                'fio': 'Иванов И.И.',
              },
            ],
      'rooms': const [],
      'links': const [],
    };

void main() {
  // ═══════════════════════════════════════════════════════════════════════
  // 1. Реестр ПУ (MetersScreen): вкладки, фильтры, права, realtime-патчинг
  // ═══════════════════════════════════════════════════════════════════════

  group('MetersScreen registry', () {
    test('Большой справочник для формы загружает одну страницу и выбранный дом по ID', () async {
      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /locations/'] = (request) => List.generate(
        request.queryParameters['limit'] as int,
        (i) => {'id': i + 1, 'name': 'Дом ${i + 1}'},
      );
      adapter.jsonHandlers['GET /locations/92715'] = (_) => {'id': 92715, 'name': 'Дом 92715'};
      adapter.jsonHandlers['GET /locations/92000'] = (_) => {'id': 92000, 'is_off_balance': true};
      final dio = Dio()..httpClientAdapter = adapter;
      final rows = await MeterService(dio).pickerLocations([1, 92715, 92000]);
      expect(adapter.calls.map((c) => c.path), ['/locations/', '/locations/92715', '/locations/92000']);
      expect(adapter.calls.first.query['off_balance'], 'exclude');
      expect(adapter.calls.first.query['directory'], isTrue);
      expect(adapter.calls.first.query['limit'], lessThanOrEqualTo(200));
      expect(rows, hasLength(MeterService.locationMenuLimit + 1));
      expect(rows.last['name'], 'Дом 92715');
    });

    testWidgets('renders tabs, KPI, filters, RBAC gating, multi-select and realtime patch', (tester) async {
      tester.view.physicalSize = const Size(1200, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /locations/'] = (_) => [
            {'id': 10, 'name': 'ул. Мира, д. 1'},
          ];
      adapter.jsonHandlers['GET /meters/stats'] = (_) => {
            'total': 5,
            'active': 5,
            'archived': 0,
            'ipu_active': 4,
            'odpu_active': 1,
            'verification_ok': 3,
            'verification_expiring': 1,
            'verification_expired': 1,
            'verification_due': 2,
            'without_gis_number': 1,
            'gis_error': 1,
            'gis_dirty': 0,
            'gis_archive_pending': 0,
            'gis_needs_action': 2,
          };
      adapter.jsonHandlers['GET /meters/'] = (opts) {
        final scope = opts.queryParameters['scope'];
        if (scope == 'odpu') {
          return {
            'total': 1,
            'limit': 50,
            'offset': 0,
            'items': [
              _meterJson(id: 201, serial: 'ODPU-99', kind: 'collective'),
            ],
          };
        }
        return {
          'total': 1,
          'limit': 50,
          'offset': 0,
          'items': [
            _meterJson(id: 101, serial: 'IPU-01', resource: 'cold_water'),
          ],
        };
      };

      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      // Кейс A: только чтение (meter.read) → нет кнопок Добавить / ГИС / Настройки
      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StubPermNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {PermissionKey.meterRead: true},
            )),
          ),
        ],
        child: const MaterialApp(home: MetersScreen()),
      ));
      await tester.pumpAndSettle();

      expect(adapter.calls.where((c) => c.path == '/locations/'), isEmpty);
      expect(find.text('ИПУ (4)'), findsOneWidget);
      expect(find.text('ОДПУ (1)'), findsOneWidget);
      expect(find.text('Поверка (2)'), findsOneWidget);
      expect(find.textContaining('IPU-01'), findsOneWidget);
      expect(find.byKey(const Key('meters_add_btn')), findsNothing);
      expect(find.byKey(const Key('meters_open_gis_btn')), findsNothing);

      // Кейс B: полные права + переключение вкладки на ОДПУ + фильтр + realtime create
      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          dioProvider.overrideWithValue(dio),
          realtimeEventBusProvider.overrideWithValue(bus),
          permissionStateProvider.overrideWith(
            () => _StubPermNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.meterRead: true,
                PermissionKey.meterWrite: true,
                PermissionKey.meterReadings: true,
                PermissionKey.meterGisExchange: true,
                PermissionKey.meterSettings: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: MetersScreen()),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('meters_add_btn')), findsOneWidget);
      expect(find.byKey(const Key('meters_open_gis_btn')), findsOneWidget);

      // Фильтр ресурса ЭЭ отправляет query resource=electricity
      await tester.tap(find.byKey(const Key('meters_res_chip_electricity')));
      await tester.pumpAndSettle();
      expect(
        adapter.calls.any(
          (c) => c.path == '/meters/' && c.query['resource'] == 'electricity',
        ),
        isTrue,
      );
      // Сбрасываем фильтр обратно на Все ресурсы
      await tester.tap(find.byKey(const Key('meters_res_chip_electricity')));
      await tester.pumpAndSettle();

      // Realtime-патчинг: публикуем meter.create → новая карточка IPU-LIVE появляется in-place!
      final listCallsBefore =
          adapter.calls.where((c) => c.path == '/meters/').length;
      bus.publish(RealtimeDomainEvent(
        entityType: 'meter',
        action: RealtimeAction.create,
        rawAction: 'create',
        entityId: '109',
        entityIdInt: 109,
        entityData: _meterJson(id: 109, serial: 'IPU-LIVE'),
        receivedAt: DateTime.now(),
      ));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(find.textContaining('IPU-LIVE'), findsOneWidget);
      expect(
        adapter.calls.where((c) => c.path == '/meters/').length,
        listCallsBefore,
      );

      // Переключаем вкладку на ОДПУ → отображается ODPU-99
      await tester.tap(find.byKey(const Key('meters_tab_odpu')));
      await tester.pumpAndSettle();
      expect(find.textContaining('ODPU-99'), findsOneWidget);

      // Мульти-выбор → кнопка «Выгрузить в ГИС выбранные»
      await tester.tap(find.byKey(const Key('meters_toggle_select_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('meters_card_201')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('meters_export_selected_btn')), findsOneWidget);

      // Вкладка «ГИС: действия» запрашивает серверный фильтр gis_needs_action=true (P1.4)
      await tester.tap(find.byKey(const Key('meters_tab_gis')));
      await tester.pumpAndSettle();
      expect(
        adapter.calls.any(
          (c) => c.path == '/meters/' && c.query['gis_needs_action'] == true,
        ),
        isTrue,
      );
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 2. Умная форма ПУ (MeterFormSheet): динамика полей и GIS-lock
  // ═══════════════════════════════════════════════════════════════════════

  group('MeterFormSheet dynamic fields & GIS-lock', () {
    testWidgets('Смена дома снимает привязку старого ЛС, доступны все страницы ЛС', (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /locations/'] = (_) => [
        {'id': 10, 'name': 'Дом А'},
        {'id': 11, 'name': 'Дом Б'},
      ];
      adapter.jsonHandlers['GET /accounts/'] = (opts) {
        final q = opts.queryParameters;
        if (q['location_id'] == 10) return [{'id': 12, 'account_number': 'Тест-А'}];
        return List.generate(501, (i) => {'id': i + 1000, 'account_number': 'Б-${i + 1}'})
            .skip(q['skip'] as int)
            .take(q['limit'] as int)
            .toList();
      };
      final dio = Dio()..httpClientAdapter = adapter;
      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: const MaterialApp(
          home: Scaffold(body: MeterFormSheet(defaultLocationId: 10, defaultAccountId: 12)),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Л/С Тест-А'), findsOneWidget);
      await tester.tap(find.byKey(const Key('meter_form_location_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дом Б').last);
      await tester.pumpAndSettle();
      expect(find.text('Л/С Тест-А'), findsNothing);
      expect(find.text('Л/С не привязан'), findsOneWidget);
      await tester.tap(find.text('Выбрать Л/С'));
      await tester.pumpAndSettle();
      final search = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
      await tester.enterText(search, 'Б-501');
      await tester.pumpAndSettle();
      expect(find.text('Л/С Б-501'), findsOneWidget);
      await tester.tap(find.text('Л/С Б-501'));
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      expect(find.text('Л/С Б-501'), findsOneWidget);
    });

    testWidgets('adapts fields by meter kind, resource, auto_calc_volume and shows GIS-lock', (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /locations/'] = (_) => [
            {'id': 10, 'name': 'ул. Мира, д. 1'},
          ];
      adapter.jsonHandlers['GET /accounts/'] = (_) => const [];
      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: const MaterialApp(
          home: Scaffold(body: MeterFormSheet()),
        ),
      ));
      await tester.pumpAndSettle();

      // По умолчанию: individual → ЛС видны, ОДПУ/комнаты/ЭЭ скрыты, базовое показание видно
      expect(find.byKey(const Key('meter_form_accounts_section')), findsOneWidget);
      expect(find.byKey(const Key('meter_form_odpu_section')), findsNothing);
      expect(find.byKey(const Key('meter_form_rooms_section')), findsNothing);
      expect(find.byKey(const Key('meter_form_electricity_section')), findsNothing);
      expect(find.byKey(const Key('meter_form_base_values_0')), findsOneWidget);

      // Включаем авторасчёт объёма → базовые показания скрываются!
      await tester.ensureVisible(find.byKey(const Key('meter_form_auto_calc_switch')));
      await tester.tap(find.byKey(const Key('meter_form_auto_calc_switch')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('meter_form_base_values_0')), findsNothing);

      // Переключаем вид ПУ на ОДПУ (collective) → ЛС скрыты, секция ОДПУ появилась!
      await tester.ensureVisible(find.byKey(const Key('meter_form_kind_dropdown')));
      await tester.tap(find.byKey(const Key('meter_form_kind_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Общедомовой (ОДПУ)').last);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('meter_form_accounts_section')), findsNothing);
      expect(find.byKey(const Key('meter_form_odpu_section')), findsOneWidget);

      // Переключаем ресурс на Электроэнергия → появляются тарифы и K трансф.
      await tester.ensureVisible(find.byKey(const Key('meter_form_res_dropdown_0')));
      await tester.tap(find.byKey(const Key('meter_form_res_dropdown_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Электроэнергия').last);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('meter_form_electricity_section')), findsOneWidget);
      expect(find.byKey(const Key('meter_form_coeff_field')), findsOneWidget);

      // Проверяем GIS-lock баннер при редактировании ПУ с gisReadingsLocked = true
      final lockedMeter = MeterModel.fromJson(
        _meterJson(id: 55, serial: 'LOCK-1', gisLocked: true),
      );
      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          home: Scaffold(
            body: MeterFormSheet(
              key: const ValueKey('edit_locked_55'),
              existing: lockedMeter,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('meter_form_gis_lock_banner')), findsOneWidget);
      expect(find.byKey(const Key('meter_form_gis_lock_confirm')), findsNothing);

      // Меняем заводской номер → появляется обязательная галочка подтверждения GIS-lock!
      await tester.enterText(
        find.byKey(const Key('meter_form_serial_field')),
        'LOCK-2',
      );
      await tester.pump();
      expect(find.byKey(const Key('meter_form_gis_lock_confirm')), findsOneWidget);

      // КР2ЕИ: точное соответствие допустимых кодов ЕИ (P0.3)
      expect(
        kMeterUnitsByResource['electricity']!.map((u) => u.code).toList(),
        equals(['245']),
      );
      expect(
        kMeterUnitsByResource['gas']!.map((u) => u.code).toList(),
        equals(['113']),
      );
      expect(
        kMeterUnitsByResource['heat']!.map((u) => u.code).toList(),
        equals(['233', 'A056', '271', '245', '246', 'A058']),
      );

      // Смена состава ресурсов при неизменном серийнике тоже активирует GIS-lock (P1.5)!
      await tester.enterText(
        find.byKey(const Key('meter_form_serial_field')),
        'LOCK-1',
      );
      await tester.pump();
      expect(find.byKey(const Key('meter_form_gis_lock_confirm')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('meter_form_add_resource_btn')));
      await tester.tap(find.byKey(const Key('meter_form_add_resource_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('meter_form_gis_lock_confirm')), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 3. Карточка ПУ и 1-шаговая замена (MeterDetailScreen)
  // ═══════════════════════════════════════════════════════════════════════

  group('MeterDetailScreen & replacement', () {
    testWidgets('opens replace dialog and posts atomic replacement payload', (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Map<String, dynamic>? replacePayload;
      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /meters/101'] = (_) =>
          _meterJson(id: 101, serial: 'OLD-1');
      adapter.jsonHandlers['GET /meters/101/values'] = (_) => const [];
      adapter.jsonHandlers['POST /meters/101/replace'] = (opts) {
        replacePayload = Map<String, dynamic>.from(opts.data as Map);
        return {
          'old': _meterJson(id: 101, serial: 'OLD-1'),
          'new': _meterJson(id: 102, serial: 'NEW-2'),
          'final_values': const [],
          'initial_values': const [],
        };
      };
      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(
            () => _StubPermNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.meterRead: true,
                PermissionKey.meterWrite: true,
                PermissionKey.meterReadings: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: MeterDetailScreen(meterId: 101)),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('meter_detail_replace_btn')));
      await tester.pumpAndSettle();

      // Заполняем серийный номер нового ПУ и финальное показание старого
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '150'); // финальное
      await tester.enterText(fields.at(1), 'NEW-2'); // новый серийный
      await tester.tap(find.text('Заменить ПУ'));
      await tester.pumpAndSettle();

      expect(replacePayload, isNotNull);
      expect(replacePayload!['new_serial_number'], 'NEW-2');
      expect((replacePayload!['final_values'] as List).first['value_t1'], '150');
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 4. Ведомость показаний (MeterBulkReadingsScreen): Enter/↓, Δ, баланс, bulk save
  // ═══════════════════════════════════════════════════════════════════════

  group('MeterBulkReadingsScreen', () {
    testWidgets('shows house balance, computes live Δ, navigates by Enter/ArrowDown and saves bulk', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Map<String, dynamic>? bulkPosted;
      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /locations/'] = (_) => [
            {'id': 10, 'name': 'ул. Мира, д. 1'},
          ];
      adapter.jsonHandlers['GET /meters/bulk-sheet'] = (_) => {
            'location_id': 10,
            'location_name': 'ул. Мира, д. 1',
            'period': '2026-11-01',
            'scope': 'ipu',
            'rows_count': 2,
            'rows': [
              {
                'meter_id': 101,
                'meter_resource_id': 1010,
                'meter_kind': 'individual',
                'serial_number': 'SN-1',
                'brand': 'Бетар',
                'model': 'СГВ-15',
                'resource': 'cold_water',
                'resource_label': 'Холодная вода',
                'tariff_count': 1,
                'apartment': '1',
                'account_number': '001',
                'verification_status': 'ok',
                'previous': {
                  'id': 1,
                  'meter_id': 101,
                  'meter_resource_id': 1010,
                  'value_t1': '100',
                  'reading_date': '2026-10-20',
                },
                'current': null,
              },
              {
                'meter_id': 102,
                'meter_resource_id': 1020,
                'meter_kind': 'individual',
                'serial_number': 'SN-2',
                'brand': 'Бетар',
                'model': 'СГВ-15',
                'resource': 'cold_water',
                'resource_label': 'Холодная вода',
                'tariff_count': 1,
                'apartment': '2',
                'account_number': '002',
                'verification_status': 'expired',
                'days_until_verification': -5,
                'previous': {
                  'id': 2,
                  'meter_id': 102,
                  'meter_resource_id': 1020,
                  'value_t1': '200',
                  'reading_date': '2026-10-20',
                },
                'current': null,
              },
            ],
            'balance': [
              {
                'resource': 'cold_water',
                'resource_label': 'Холодная вода',
                'default_unit_label': 'м³',
                'odpu_count': 1,
                'odpu_with_reading': 1,
                'odpu_delta': '30',
                'ipu_count': 2,
                'ipu_with_reading': 0,
                'ipu_missing': 2,
                'ipu_delta': '0',
                'diff': '30',
                'diff_pct': '100',
              },
            ],
          };
      adapter.jsonHandlers['POST /meters/values/bulk'] = (opts) {
        bulkPosted = Map<String, dynamic>.from(opts.data as Map);
        return {
          'period': '2026-11-01',
          'saved_count': 1,
          'error_count': 1,
          'results': [
            {
              'index': 0,
              'meter_id': 101,
              'meter_resource_id': 1010,
              'status': 'saved',
              'value_id': 501,
            },
            {
              'index': 1,
              'meter_id': 102,
              'meter_resource_id': 1020,
              'status': 'error',
              'code': 'METER_DECREASED',
              'message': 'Показание меньше предыдущего',
            },
          ],
        };
      };
      adapter.jsonHandlers['GET /meters/balance'] = (_) => {
            'location_id': 10,
            'location_name': 'ул. Мира, д. 1',
            'period': '2026-11-01',
            'resources': [
              {
                'resource': 'cold_water',
                'resource_label': 'Холодная вода',
                'default_unit_label': 'м³',
                'odpu_count': 1,
                'odpu_with_reading': 1,
                'odpu_delta': '30',
                'ipu_count': 2,
                'ipu_with_reading': 1,
                'ipu_missing': 1,
                'ipu_delta': '12.5',
                'diff': '17.5',
                'diff_pct': '58.33',
              },
            ],
          };

      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(
            () => _StubPermNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.meterRead: true,
                PermissionKey.meterReadings: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: MeterBulkReadingsScreen()),
      ));
      await tester.pumpAndSettle();

      // Сводка дома видна
      expect(find.byKey(const Key('bulk_balance_card')), findsOneWidget);
      expect(find.textContaining('Без показаний ИПУ: 2 из 2'), findsOneWidget);

      // Вводим показание в 1-ю строку → живой Δ = 12,5
      final field1 = find.byKey(const Key('bulk_input_t1_1010'));
      final field2 = find.byKey(const Key('bulk_input_t1_1020'));
      await tester.tap(field1);
      await tester.enterText(field1, '112,5');
      await tester.pump();
      expect(find.text('Δ 12,5'), findsOneWidget);

      // Стрелка ↓ переводит фокус на 2-ю строку!
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(tester.widget<TextField>(field2).focusNode?.hasFocus, isTrue);

      // Вводим показание во 2-ю строку и сохраняем ведомость
      await tester.enterText(field2, '190');
      await tester.pump();
      await tester.tap(find.byKey(const Key('bulk_save_btn')));
      await tester.pumpAndSettle();

      expect(bulkPosted, isNotNull);
      expect((bulkPosted!['items'] as List).length, 2);
      expect(find.text('✓ Сохранено'), findsOneWidget);
      expect(find.textContaining('Показание меньше предыдущего'), findsOneWidget);
      expect(find.textContaining('Без показаний ИПУ: 1 из 2'), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 5. Мастер ГИС ЖКХ (MeterGisExchangeSheet): validate → export → dry-run → apply
  // ═══════════════════════════════════════════════════════════════════════

  group('MeterGisExchangeSheet wizard', () {
    testWidgets('В мастере ГИС можно найти дом за пределами первых двенадцати', (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /locations/'] = (_) => List.generate(
            101, (i) => {'id': i + 1, 'name': 'Дом ${i + 1}'},
          );
      adapter.jsonHandlers['POST /meters/gis/validate'] = (_) => {
            'mode': 'info',
            'items': [],
          };
      final dio = Dio()..httpClientAdapter = adapter;
      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: const MaterialApp(home: Scaffold(body: MeterGisExchangeSheet())),
      ));
      await tester.pumpAndSettle();

      final field = find.descendant(
        of: find.byType(DropdownMenu<int>),
        matching: find.byType(TextField),
      );
      await tester.tap(field);
      await tester.enterText(field, 'Дом 101');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дом 101').last);
      await tester.pumpAndSettle();
      final request = adapter.calls.lastWhere((c) => c.path == '/meters/gis/validate');
      expect(request.data['location_ids'], [101]);
      expect(find.widgetWithText(FilterChip, 'Дом 101'), findsOneWidget);
    });

    testWidgets('runs pre-flight validation, downloads valid export, imports dry-run then apply', (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      MeterExportDownloadResult? downloaded;
      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /locations/'] = (_) => [
            {'id': 10, 'name': 'ул. Мира, д. 1'},
          ];
      adapter.jsonHandlers['POST /meters/gis/validate'] = (_) => {
            'mode': 'info',
            'total_checked': 3,
            'ready_count': 2,
            'error_count': 1,
            'warning_count': 0,
            'valid_meter_ids': [101, 102],
            'invalid_meter_ids': [103],
            'by_code': {'NO_HOUSE_GIS_NUMBER': 1},
            'items': [
              {
                'meter_id': 103,
                'serial_number': 'BAD-3',
                'address': 'ул. Мира, д. 1',
                'column': 'G',
                'code': 'NO_HOUSE_GIS_NUMBER',
                'severity': 'error',
                'message': 'Нет уникального номера дома',
                'fix_hint': 'Загрузите Экспорт объектов ЖФ',
              },
            ],
          };
      adapter.rawHandlers['GET /meters/gis/export/info'] = (_) async {
        final name = Uri.encodeComponent('Сведения о ПУ.xlsx');
        return ResponseBody.fromBytes(
          Uint8List.fromList([0x50, 0x4B, 0x03, 0x04]),
          200,
          headers: {
            Headers.contentTypeHeader: [
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ],
            'content-disposition': ['attachment; filename*=utf-8\'\'$name'],
            'x-export-batch-id': ['7'],
            'x-export-rows': ['2'],
            'x-export-files': ['1'],
          },
        );
      };
      adapter.jsonHandlers['POST /meters/gis/import/info-result'] = (opts) {
        final isDry = opts.queryParameters['dry_run'] == true;
        return {
          'kind': 'info-result',
          'dry_run': isDry,
          'batch_id': isDry ? null : 8,
          'file_name': 'result.xlsx',
          'created': 0,
          'updated': 2,
          'skipped': 0,
          'errors_total': 0,
          'errors': const [],
          'warnings_total': 0,
          'warnings': const [],
          'rows_total': 2,
          'rows': [
            {
              'row': 2,
              'status': 'updated',
              'meter_id': 101,
              'message': 'Присвоен номер ГИС 77001122',
            },
          ],
        };
      };
      adapter.jsonHandlers['GET /meters/gis/manual-actions'] = (_) => {
            'total': 1,
            'items': [
              {
                'meter_id': 101,
                'action_kind': 'archive_in_gis',
                'serial_number': 'SN-ARCH',
                'gis_meter_number': '77001122',
                'status': 'archived',
                'gis_sync_status': 'accepted',
                'instruction': 'Архивируйте прибор в ЛК ГИС ЖКХ',
              },
            ],
          };
      adapter.jsonHandlers['GET /meters/gis/batches'] = (_) => {
            'total': 1,
            'limit': 50,
            'offset': 0,
            'items': [
              {
                'id': 8,
                'kind': 'import_info_result',
                'file_name': 'result.xlsx',
                'files_count': 1,
                'rows_total': 2,
                'rows_ok': 2,
                'rows_error': 0,
                'dry_run': false,
                'created_at': '2026-12-09T03:00:00',
              },
            ],
          };
      adapter.jsonHandlers['GET /meters/gis/templates'] = (_) => [
            {
              'kind': 'info',
              'title': 'Сведения о ПУ',
              'template': 'meters_info.xlsx',
              'available': true,
              'type': 'ImpMDDatav2',
              'version': '11.13.0.1',
            },
          ];

      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          home: Scaffold(
            body: MeterGisExchangeSheet(
              filePickerOverride: () async => UploadFile(
                name: 'result.xlsx',
                bytes: Uint8List.fromList([1, 2, 3]),
              ),
              onExportDownloaded: (res) async {
                downloaded = res;
              },
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // 1) Предпроверка сработала, группа ошибок видна
      expect(find.text('Готовы: 2'), findsOneWidget);
      expect(find.byKey(const Key('gis_wizard_code_NO_HOUSE_GIS_NUMBER')), findsOneWidget);

      // 2) Скачать валидные (2)
      await tester.tap(find.byKey(const Key('gis_wizard_export_valid_btn')));
      await tester.pumpAndSettle();
      expect(downloaded, isNotNull);
      expect(downloaded!.fileName, 'Сведения о ПУ.xlsx');
      expect(downloaded!.rowsCount, 2);

      // 3) Вкладка «Загрузка из ГИС»: выбираем файл → dry-run → apply
      await tester.tap(find.byKey(const Key('gis_wizard_tab_import')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('gis_wizard_pick_file_btn')));
      await tester.pumpAndSettle();
      expect(find.text('result.xlsx'), findsOneWidget);

      await tester.tap(find.byKey(const Key('gis_wizard_import_dry_btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Предпросмотр (без сохранения в базу)'), findsOneWidget);
      expect(find.textContaining('Обновлено: 2'), findsOneWidget);

      await tester.tap(find.byKey(const Key('gis_wizard_import_apply_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Импорт применён'), findsOneWidget);

      // 4) Вкладка «История и действия» → ручные действия + conf-версия + пакеты
      await tester.tap(find.byKey(const Key('gis_wizard_tab_history')));
      await tester.pumpAndSettle();
      expect(find.textContaining('SN-ARCH'), findsOneWidget);
      expect(find.textContaining('ImpMDDatav2'), findsOneWidget);
      expect(find.textContaining('import_info_result'), findsOneWidget);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 6. Контрактные автотесты wire-payload (P0.1–P0.3 и P1.5)
  // ═══════════════════════════════════════════════════════════════════════

  group('Wire-payload contract tests (P0.1-P0.3 & P1.5)', () {
    testWidgets(
      'MeterFormSheet sends exact heat, КР2ЕИ unit codes (A058/245/113) and install_place inlet/outlet',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final capturedPosts = <Map<String, dynamic>>[];
        final adapter = _MockAdapter();
        adapter.jsonHandlers['GET /locations/'] = (_) => [
              {'id': 10, 'name': 'ул. Мира, д. 1'},
            ];
        adapter.jsonHandlers['GET /accounts/'] = (_) => {
              'items': [
                {'id': 50, 'account_number': '5001', 'fio': 'Иванов', 'gis_premises_number': '1'},
              ],
            };
        adapter.jsonHandlers['POST /meters/'] = (opts) {
          final body = Map<String, dynamic>.from(opts.data as Map);
          capturedPosts.add(body);
          return _meterJson(id: 300 + capturedPosts.length, serial: body['serial_number'] as String);
        };

        final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

        Future<void> pumpForm() async {
          await tester.pumpWidget(ProviderScope(
            key: UniqueKey(),
            overrides: [dioProvider.overrideWithValue(dio)],
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      key: const Key('open_contract_form_btn'),
                      onPressed: () => showMeterFormSheet(
                        ctx,
                        defaultLocationId: 10,
                        defaultMeterKind: 'individual',
                      ),
                      child: const Text('Открыть форму'),
                    ),
                  ),
                ),
              ),
            ),
          ));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('open_contract_form_btn')));
          await tester.pumpAndSettle();
        }

        // --- Прогон 1: создание ИПУ (не ОДПУ!) с ресурсами heat (A058), electricity (245), gas (113) + install_place='inlet'
        await pumpForm();

        await tester.enterText(find.byKey(const Key('meter_form_serial_field')), 'HEAT-IN-1');
        await tester.enterText(find.byKey(const Key('meter_form_brand_field')), 'Теплоком');
        await tester.enterText(find.byKey(const Key('meter_form_model_field')), 'ВКТ-7');

        // 1-й ресурс: переключаем с cold_water на «Тепловая энергия» ('heat') и ЕИ 'A058' (Мегаджоуль)
        final res0 = find.byKey(const Key('meter_form_res_dropdown_0'));
        await tester.ensureVisible(res0);
        await tester.tap(res0);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Тепловая энергия').last);
        await tester.pumpAndSettle();
        // При смене ресурса список ЕИ переключился на КР2ЕИ тепла (дефолт Гкал '233')
        expect(find.text('Гигакалория (Гкал)'), findsOneWidget);

        final unit0 = find.byKey(const Key('meter_form_unit_dropdown_0'));
        await tester.ensureVisible(unit0);
        await tester.tap(unit0);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Мегаджоуль (МДж)').last);
        await tester.pumpAndSettle();

        // 2-й ресурс: «Электроэнергия» ('electricity') → КР2ЕИ '245'
        final addResBtn = find.byKey(const Key('meter_form_add_resource_btn'));
        await tester.ensureVisible(addResBtn);
        await tester.tap(addResBtn);
        await tester.pumpAndSettle();

        final res1 = find.byKey(const Key('meter_form_res_dropdown_1'));
        await tester.ensureVisible(res1);
        await tester.tap(res1);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Электроэнергия').last);
        await tester.pumpAndSettle();

        // 3-й ресурс: «Газ» ('gas') → КР2ЕИ '113'
        await tester.ensureVisible(addResBtn);
        await tester.tap(addResBtn);
        await tester.pumpAndSettle();

        final res2 = find.byKey(const Key('meter_form_res_dropdown_2'));
        await tester.ensureVisible(res2);
        await tester.tap(res2);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Газ').last);
        await tester.pumpAndSettle();

        // Включаем multi_meter_volume (работает и для ИПУ!) и выбираем 'inlet'
        final multiSw = find.byKey(const Key('meter_form_multi_meter_switch'));
        await tester.ensureVisible(multiSw);
        await tester.tap(multiSw);
        await tester.pumpAndSettle();

        final placeDd = find.byKey(const Key('meter_form_install_place_dropdown'));
        await tester.ensureVisible(placeDd);
        await tester.tap(placeDd);
        await tester.pumpAndSettle();
        await tester.tap(find.text('На входе / на подающем трубопроводе').last);
        await tester.pumpAndSettle();

        // Сохраняем → проверяем точный JSON payload
        await tester.tap(find.byKey(const Key('meter_form_submit_btn')));
        await tester.pumpAndSettle();

        expect(capturedPosts.length, 1);
        final p1 = capturedPosts.first;
        expect(p1['multi_meter_volume'], isTrue);
        expect(p1['install_place'], 'inlet');
        final resList = (p1['resources'] as List).cast<Map<String, dynamic>>();
        expect(resList.length, 3);
        expect(resList[0]['resource'], 'heat');
        expect(resList[0]['unit_code'], 'A058');
        expect(resList[1]['resource'], 'electricity');
        expect(resList[1]['unit_code'], '245');
        expect(resList[2]['resource'], 'gas');
        expect(resList[2]['unit_code'], '113');

        // --- Прогон 2: выбор 'outlet' (На выходе / на обратном трубопроводе)
        await pumpForm();
        await tester.enterText(find.byKey(const Key('meter_form_serial_field')), 'HEAT-OUT-2');
        await tester.enterText(find.byKey(const Key('meter_form_brand_field')), 'Теплоком');
        await tester.enterText(find.byKey(const Key('meter_form_model_field')), 'ВКТ-7');

        final multiSw2 = find.byKey(const Key('meter_form_multi_meter_switch'));
        await tester.ensureVisible(multiSw2);
        await tester.tap(multiSw2);
        await tester.pumpAndSettle();

        final placeDd2 = find.byKey(const Key('meter_form_install_place_dropdown'));
        await tester.ensureVisible(placeDd2);
        await tester.tap(placeDd2);
        await tester.pumpAndSettle();
        await tester.tap(find.text('На выходе / на обратном трубопроводе').last);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('meter_form_submit_btn')));
        await tester.pumpAndSettle();

        expect(capturedPosts.length, 2);
        expect(capturedPosts[1]['multi_meter_volume'], isTrue);
        expect(capturedPosts[1]['install_place'], 'outlet');
      },
    );

    testWidgets(
      'Archive dialog sends valid backend archive_reason; 3-tariff verify & replace send T1/T2/T3',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        Map<String, dynamic>? archivePayload;
        Map<String, dynamic>? verifyPayload;
        Map<String, dynamic>? replacePayload;

        final meter3T = <String, dynamic>{
          ..._meterJson(id: 77, serial: 'EL-3T-77', resource: 'electricity'),
          'tariff_count': 3,
          'gis_meter_number': 'GIS-77',
          'resources': [
            {
              'id': 7701,
              'resource': 'electricity',
              'unit_code': '245',
              'is_primary': true,
              'sort_order': 0,
              'base_value_t1': '100',
              'base_value_t2': '50',
              'base_value_t3': '25',
              'last_value': {
                'id': 9001,
                'meter_id': 77,
                'meter_resource_id': 7701,
                'period': '2026-10-01',
                'reading_date': '2026-10-20',
                'reading_type': 'current',
                'value_t1': '1200',
                'value_t2': '600',
                'value_t3': '300',
                'source': 'cashier',
                'status': 'active',
              },
            },
          ],
        };

        final adapter = _MockAdapter();
        adapter.jsonHandlers['GET /meters/77'] = (_) => meter3T;
        adapter.jsonHandlers['GET /meters/77/values'] = (_) => {
              'total': 0,
              'limit': 120,
              'offset': 0,
              'items': const [],
            };
        adapter.jsonHandlers['GET /action-logs/'] = (_) => const [];
        adapter.jsonHandlers['POST /meters/77/archive'] = (opts) {
          archivePayload = Map<String, dynamic>.from(opts.data as Map);
          return {...meter3T, 'status': 'archived'};
        };
        adapter.jsonHandlers['POST /meters/77/verify'] = (opts) {
          verifyPayload = Map<String, dynamic>.from(opts.data as Map);
          return {'meter': meter3T, 'values': const []};
        };
        adapter.jsonHandlers['POST /meters/77/replace'] = (opts) {
          replacePayload = Map<String, dynamic>.from(opts.data as Map);
          return {
            'old_meter': {...meter3T, 'status': 'archived'},
            'new_meter': _meterJson(id: 78, serial: 'EL-3T-NEW', resource: 'electricity'),
            'final_values': const [],
            'initial_values': const [],
          };
        };

        final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

        await tester.pumpWidget(ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(
              () => _StubPermNotifier(const PermissionSnapshot(
                isLoaded: true,
                permissions: {
                  PermissionKey.meterRead: true,
                  PermissionKey.meterWrite: true,
                  PermissionKey.meterReadings: true,
                },
              )),
            ),
          ],
          child: const MaterialApp(home: MeterDetailScreen(meterId: 77)),
        ));
        await tester.pumpAndSettle();

        // 1) Архивация → выбираем 'verification_expired' (Истёк срок поверки)
        await tester.tap(find.byKey(const Key('meter_detail_archive_btn')));
        await tester.pumpAndSettle();

        final archDropdown = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(DropdownButtonFormField<String>),
        );
        await tester.tap(archDropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Истекла поверка').last);
        await tester.pumpAndSettle();

        await tester.tap(find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'В архив'),
        ));
        await tester.pumpAndSettle();

        expect(archivePayload, isNotNull);
        expect(archivePayload!['archive_reason'], 'verification_expired');
        expect(
          const {'replacement', 'malfunction', 'verification_expired', 'dismantled', 'other'},
          contains(archivePayload!['archive_reason']),
        );

        // 2) Поверка 3-тарифного ПУ → вводим Т1, Т2, Т3
        await tester.tap(find.byKey(const Key('meter_detail_verify_btn')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Поверочное показание Т1 (необяз.)'),
          '1500,5',
        );
        await tester.enterText(find.byKey(const Key('verify_value_t2_field')), '820,25');
        await tester.enterText(find.byKey(const Key('verify_value_t3_field')), '410,125');
        await tester.tap(find.widgetWithText(FilledButton, 'Зафиксировать'));
        await tester.pumpAndSettle();

        expect(verifyPayload, isNotNull);
        final verifyVals = (verifyPayload!['values'] as List).cast<Map<String, dynamic>>();
        expect(verifyVals.length, 1);
        expect(verifyVals[0]['meter_resource_id'], 7701);
        expect(verifyVals[0]['reading_type'], 'verification');
        expect(verifyVals[0]['value_t1'], '1500.5');
        expect(verifyVals[0]['value_t2'], '820.25');
        expect(verifyVals[0]['value_t3'], '410.125');

        // 3) Замена 3-тарифного ПУ → причина 'malfunction', финальные Т1/Т2/Т3 и начальные Т1/Т2/Т3
        await tester.tap(find.byKey(const Key('meter_detail_replace_btn')));
        await tester.pumpAndSettle();

        final repReasonDd = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(DropdownButtonFormField<String>),
        );
        await tester.tap(repReasonDd);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Неисправность').last);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Финальное показание Т1 старого ПУ'),
          '1600',
        );
        await tester.enterText(find.byKey(const Key('replace_final_t2_field')), '900,5');
        await tester.enterText(find.byKey(const Key('replace_final_t3_field')), '450,75');
        await tester.enterText(
          find.widgetWithText(TextField, 'Заводской номер нового ПУ *'),
          'EL-3T-NEW',
        );
        await tester.enterText(find.widgetWithText(TextField, 'Начальное Т1'), '10');
        await tester.enterText(find.byKey(const Key('replace_init_t2_field')), '5,5');
        await tester.enterText(find.byKey(const Key('replace_init_t3_field')), '2,25');

        await tester.tap(find.widgetWithText(FilledButton, 'Заменить ПУ'));
        await tester.pumpAndSettle();

        expect(replacePayload, isNotNull);
        expect(replacePayload!['archive_reason'], 'malfunction');
        expect(replacePayload!['new_serial_number'], 'EL-3T-NEW');
        final finVals = (replacePayload!['final_values'] as List).cast<Map<String, dynamic>>();
        expect(finVals[0]['meter_resource_id'], 7701);
        expect(finVals[0]['value_t1'], '1600');
        expect(finVals[0]['value_t2'], '900.5');
        expect(finVals[0]['value_t3'], '450.75');
        final initVals = (replacePayload!['initial_values'] as List).cast<Map<String, dynamic>>();
        expect(initVals[0]['resource'], 'electricity');
        expect(initVals[0]['value_t1'], '10');
        expect(initVals[0]['value_t2'], '5.5');
        expect(initVals[0]['value_t3'], '2.25');
      },
    );
  });
}
