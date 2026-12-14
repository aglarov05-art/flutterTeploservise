import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/meter_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_meters_card.dart';
import 'package:teploservice_flutter/screens/cashier_detail_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/meter_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/utils/meter_number.dart';
import 'package:teploservice_flutter/utils/upload_file.dart';
import 'package:teploservice_flutter/widgets/meters/meter_reading_sheet.dart';

class _StubPermNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _StubPermNotifier(this._snap);
  @override
  PermissionSnapshot build() => _snap;
}

class _RecordedCall {
  final String method;
  final String path;
  final Map<String, dynamic> query;
  final Map<String, dynamic> headers;
  final dynamic data;

  _RecordedCall({
    required this.method,
    required this.path,
    required this.query,
    required this.headers,
    required this.data,
  });
}

class _MockAdapter implements HttpClientAdapter {
  final Map<String, Future<ResponseBody> Function(RequestOptions)> rawHandlers =
      {};
  final Map<String, dynamic Function(RequestOptions)> jsonHandlers = {};
  final List<_RecordedCall> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(_RecordedCall(
      method: options.method,
      path: options.path,
      query: Map<String, dynamic>.from(options.queryParameters),
      headers: Map<String, dynamic>.from(options.headers),
      data: options.data,
    ));

    final key = '${options.method} ${options.path}';
    final rawFn = rawHandlers[key];
    if (rawFn != null) {
      return rawFn(options);
    }
    final jsonFn = jsonHandlers[key];
    if (jsonFn == null) {
      return ResponseBody.fromString(
        jsonEncode({'detail': 'Not found: $key'}),
        404,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    final payload = jsonFn(options);
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _sampleMeterJson({
  int id = 101,
  String serial = 'SN-001',
  String resource = 'cold_water',
  int tariffCount = 1,
  String verificationStatus = 'ok',
  int? daysUntil = 200,
  String? nextVerificationDate = '2028-01-10',
  String? gisMeterNumber = '11223344',
  String gisSyncStatus = 'accepted',
  String? latestT1 = '120.5',
  String? latestT2,
  String? latestDate = '2026-10-20',
  int? digitCapacity = 5,
  bool autoCalcVolume = false,
  String? transformationCoeff,
}) =>
    {
      'id': id,
      'organization_id': 1,
      'meter_kind': 'individual',
      'meter_kind_label': 'Индивидуальный',
      'location_id': 10,
      'location_name': 'ул. Советская, д. 10',
      'serial_number': serial,
      'brand': 'Бетар',
      'model': 'СГВ-15',
      'gis_meter_number': gisMeterNumber,
      'has_gis_number': gisMeterNumber != null,
      'status': 'active',
      'tariff_count': tariffCount,
      'transformation_coeff': transformationCoeff,
      'digit_capacity': digitCapacity,
      'auto_calc_volume': autoCalcVolume,
      'verification_status': verificationStatus,
      'days_until_verification': daysUntil,
      'next_verification_date': nextVerificationDate,
      'gis_sync_status': gisSyncStatus,
      'gis_readings_locked': false,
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
          'base_value_t1': '100',
          'base_reading_date': '2026-01-01',
          if (latestT1 != null)
            'latest_value': {
              'id': id * 100,
              'meter_id': id,
              'meter_resource_id': id * 10,
              'resource': resource,
              'period': '2026-10-01',
              'reading_date': latestDate,
              'reading_type': 'current',
              'value_t1': latestT1,
              'value_t2': ?latestT2,
              'delta_t1': '10',
              'source': 'cashier',
              'status': 'active',
            },
        },
      ],
      'accounts': [
        {
          'id': 1,
          'account_id': 12,
          'is_primary': true,
          'account_number': '0077-1',
        },
      ],
      'rooms': const [],
      'links': const [],
    };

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

void main() {
  // ═══════════════════════════════════════════════════════════════════════
  // 1. MeterNumber — fixed-point BigInt (10^7) без double
  // ═══════════════════════════════════════════════════════════════════════

  group('MeterNumber fixed-point BigInt arithmetic', () {
    test('parses comma, dot, NBSP spaces and 7 fractional digits without precision loss', () {
      final a = MeterNumber.parse('1 234,5678901');
      final b = MeterNumber.parse('0,0000009');
      expect(a.toApiString(), '1234.5678901');
      expect(a.toDisplayString(), '1234,5678901');
      expect((a + b).toApiString(), '1234.567891');
      expect((a - b).toApiString(), '1234.5678892');

      // 15 целых и 7 дробных знаков (предел Numeric(22, 7)).
      final huge = MeterNumber.parse('999999999999999.1234567');
      expect(huge.toApiString(), '999999999999999.1234567');

      // 16 целых или 8 значащих дробных — ошибка формата.
      expect(MeterNumber.tryParse('1000000000000000'), isNull);
      expect(MeterNumber.tryParse('1.12345678'), isNull);
      expect(MeterNumber.tryParse('abc'), isNull);
      expect(MeterNumber.tryParse(''), isNull);
    });

    test('multiplies with HALF_UP rounding to 7 decimals', () {
      final v = MeterNumber.parse('0.0000005');
      final k = MeterNumber.parse('3');
      expect(v.multiply(k).toApiString(), '0.0000015');

      final frac = MeterNumber.parse('0.0000003');
      final half = MeterNumber.parse('0.5');
      // 0.00000015 → HALF_UP → 0.0000002
      expect(frac.multiply(half).toApiString(), '0.0000002');
    });

    test('computeDelta handles normal, K_transf, volumeMode, decrease error and rollover', () {
      final prev = MeterNumber.parse('120.5');
      final cur = MeterNumber.parse('135.75');
      final delta = MeterNumber.computeDelta(previous: prev, current: cur);
      expect(delta?.toApiString(), '15.25');

      // Коэффициент трансформации K = 40
      final deltaK = MeterNumber.computeDelta(
        previous: MeterNumber.parse('10.25'),
        current: MeterNumber.parse('12.75'),
        coeff: MeterNumber.parse('40'),
      );
      expect(deltaK?.toApiString(), '100');

      // Режим авторасчёта объёма (volumeMode = true) — НЕ умножается на K_transf (как domain.py)
      final vol = MeterNumber.computeDelta(
        previous: prev,
        current: MeterNumber.parse('5.5'),
        coeff: MeterNumber.parse('40'),
        volumeMode: true,
      );
      expect(vol?.toApiString(), '5.5');

      // Снижение показаний без rollover → MeterDeltaError(decreased)
      expect(
        () => MeterNumber.computeDelta(
          previous: MeterNumber.parse('120.5'),
          current: MeterNumber.parse('119.9'),
        ),
        throwsA(
          isA<MeterDeltaError>().having(
            (e) => e.code,
            'code',
            MeterDeltaErrorCode.decreased,
          ),
        ),
      );

      // Переход через 0 без разрядности → rolloverDigitsRequired
      expect(
        () => MeterNumber.computeDelta(
          previous: MeterNumber.parse('99980'),
          current: MeterNumber.parse('15'),
          rollover: true,
        ),
        throwsA(
          isA<MeterDeltaError>().having(
            (e) => e.code,
            'code',
            MeterDeltaErrorCode.rolloverDigitsRequired,
          ),
        ),
      );

      // Переход через 0 с 5 разрядами: (100000 - 99980) + 15 = 35
      final rolloverDelta = MeterNumber.computeDelta(
        previous: MeterNumber.parse('99980'),
        current: MeterNumber.parse('15'),
        rollover: true,
        digitCapacity: 5,
      );
      expect(rolloverDelta?.toApiString(), '35');

      // Слишком малая разрядность (4 для 99980) → rolloverDigitsTooSmall
      expect(
        () => MeterNumber.computeDelta(
          previous: MeterNumber.parse('99980'),
          current: MeterNumber.parse('15'),
          rollover: true,
          digitCapacity: 4,
        ),
        throwsA(
          isA<MeterDeltaError>().having(
            (e) => e.code,
            'code',
            MeterDeltaErrorCode.rolloverDigitsTooSmall,
          ),
        ),
      );
    });

    test('MeterUiHelper enums and labels match backend contracts (P0.1-P0.2, P1.2)', () {
      expect(MeterUiHelper.resourceCodes, contains('heat'));
      expect(MeterUiHelper.resourceCodes, isNot(contains('heating')));
      expect(MeterUiHelper.resourceLabel('heat'), 'Тепловая энергия');
      expect(MeterUiHelper.defaultUnitLabel('heat'), 'Гкал');

      expect(
        MeterUiHelper.archiveReasonCodes,
        equals([
          'replacement',
          'malfunction',
          'verification_expired',
          'dismantled',
          'other',
        ]),
      );
      expect(MeterUiHelper.archiveReasonLabel('malfunction'), 'Неисправность');
      expect(
        MeterUiHelper.archiveReasonLabel('verification_expired'),
        'Истекла поверка',
      );
      expect(MeterUiHelper.valueSourceLabel('legacy'), 'Перенос');
      expect(
        MeterUiHelper.anomalyLabel('abs_limit'),
        'Превышен предельный расход',
      );
      expect(
        MeterUiHelper.anomalyLabel('out_of_window'),
        'Вне окна передачи жильцом',
      );
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 2. Парсинг моделей и MeterService (URL, заголовки, multipart, RFC 5987)
  // ═══════════════════════════════════════════════════════════════════════

  group('Meter models & MeterService HTTP contract', () {
    test('parses AccountMetersSummary and MeterValidationReport accurately', () {
      final summary = AccountMetersSummary.fromJson({
        'account_id': 12,
        'account_number': '0077-1',
        'location_id': 10,
        'total': 2,
        'expiring_count': 1,
        'expired_count': 0,
        'items': [
          _sampleMeterJson(id: 1, serial: 'W-1', verificationStatus: 'ok'),
          _sampleMeterJson(
            id: 2,
            serial: 'W-2',
            resource: 'hot_water',
            verificationStatus: 'expiring',
            daysUntil: 14,
            gisMeterNumber: null,
          ),
        ],
      });
      expect(summary.total, 2);
      expect(summary.verificationAlertCount, 1);
      expect(summary.items[0].hasGisNumber, isTrue);
      expect(summary.items[1].hasGisNumber, isFalse);
      expect(summary.items[1].primaryResource?.shortUnit, 'м³');

      final report = MeterValidationReport.fromJson({
        'mode': 'info',
        'total_checked': 5,
        'ready_count': 4,
        'error_count': 1,
        'warning_count': 2,
        'valid_meter_ids': [1, 2, 3, 4],
        'invalid_meter_ids': [5],
        'by_code': {'NO_HOUSE_GIS_NUMBER': 1},
        'items': [
          {
            'meter_id': 5,
            'serial_number': 'SN-5',
            'address': 'ул. Мира, 1',
            'column': 'G',
            'code': 'NO_HOUSE_GIS_NUMBER',
            'severity': 'error',
            'message': 'Нет уникального номера дома в ГИС',
            'fix_hint': 'Загрузите Экспорт объектов ЖФ',
          },
        ],
      });
      expect(report.errorCount, 1);
      expect(report.items.single.isError, isTrue);
      expect(report.byCode['NO_HOUSE_GIS_NUMBER'], 1);
    });

    test('MeterService sends Idempotency-Key, If-Unmodified-Since, multipart UploadFile and decodes RFC 5987 filename', () async {
      final adapter = _MockAdapter();
      adapter.jsonHandlers['POST /meters/101/values'] = (opts) => {
            'id': 901,
            'meter_id': 101,
            'meter_resource_id': 1010,
            'resource': 'cold_water',
            'period': '2026-11-01',
            'reading_date': '2026-11-20',
            'reading_type': 'current',
            'value_t1': '130.5',
            'delta_t1': '10',
            'source': 'cashier',
            'status': 'active',
          };
      adapter.jsonHandlers['PATCH /meters/101'] = (_) => _sampleMeterJson(id: 101);
      adapter.jsonHandlers['POST /meters/gis/import/info-result'] = (_) => {
            'kind': 'info-result',
            'dry_run': true,
            'created': 0,
            'updated': 2,
            'skipped': 0,
            'errors_total': 0,
            'errors': const [],
            'warnings_total': 0,
            'warnings': const [],
            'rows_total': 2,
            'rows': const [],
          };
      adapter.rawHandlers['GET /meters/gis/export/info'] = (_) async {
        final utf8Encoded = Uri.encodeComponent('Сведения о ПУ 2026.xlsx');
        return ResponseBody.fromBytes(
          Uint8List.fromList([0x50, 0x4B, 0x03, 0x04]),
          200,
          headers: {
            Headers.contentTypeHeader: [
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ],
            'content-disposition': [
              'attachment; filename="meters.xlsx"; filename*=utf-8\'\'$utf8Encoded',
            ],
            'x-export-batch-id': ['42'],
            'x-export-rows': ['17'],
            'x-export-files': ['1'],
          },
        );
      };

      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;
      final service = MeterService(dio);

      // 1) addValue → Idempotency-Key + строковое value_t1
      final saved = await service.addValue(
        101,
        meterResourceId: 1010,
        readingDate: DateTime(2026, 11, 20),
        valueT1: '130.5',
        source: 'cashier',
      );
      expect(saved.valueT1, '130.5');
      final addCall = adapter.calls.last;
      expect(addCall.headers['Idempotency-Key'], isA<String>());
      expect((addCall.headers['Idempotency-Key'] as String).length, greaterThan(10));
      expect((addCall.data as Map)['value_t1'], '130.5');

      // 2) updateMeter → If-Unmodified-Since
      await service.updateMeter(
        101,
        {'notes': 'ok'},
        ifUnmodifiedSince: '2026-10-20T12:00:00Z',
      );
      expect(
        adapter.calls.last.headers['If-Unmodified-Since'],
        '2026-10-20T12:00:00Z',
      );

      // 3) importGis → FormData with MultipartFile.fromBytes (no dart:io)
      final report = await service.importGis(
        kind: 'info-result',
        file: UploadFile(
          name: 'gis_result.xlsx',
          bytes: Uint8List.fromList([1, 2, 3, 4]),
        ),
        dryRun: true,
      );
      expect(report.dryRun, isTrue);
      expect(report.updated, 2);
      expect(adapter.calls.last.data, isA<FormData>());
      expect(adapter.calls.last.query['dry_run'], isTrue);

      // 4) exportGisInfo → RFC 5987 lowercase utf-8'' filename + headers
      final exportRes = await service.exportGisInfo(locationIds: [10], onlyValid: true);
      expect(exportRes.fileName, 'Сведения о ПУ 2026.xlsx');
      expect(exportRes.batchId, 42);
      expect(exportRes.rowsCount, 17);
      expect(exportRes.filesCount, 1);
      expect(exportRes.bytes, [0x50, 0x4B, 0x03, 0x04]);
    });

    test('extractMeterError parses structured domain detail', () {
      final err = DioException(
        requestOptions: RequestOptions(path: '/meters/1/values'),
        response: Response(
          requestOptions: RequestOptions(path: '/meters/1/values'),
          statusCode: 422,
          data: {
            'detail': {
              'code': 'METER_DECREASED',
              'message': 'Показание меньше предыдущего',
            },
          },
        ),
      );
      final parsed = extractMeterError(err);
      expect(parsed.code, 'METER_DECREASED');
      expect(parsed.message, 'Показание меньше предыдущего');
      expect(parsed.statusCode, 422);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 3. Виджет-тесты: CashierMetersCard (бейджи, RBAC) и MeterReadingSheet
  // ═══════════════════════════════════════════════════════════════════════

  group('CashierMetersCard & MeterReadingSheet widgets', () {
    testWidgets('CashierMetersCard displays verification & GIS badges and gates write buttons by RBAC', (tester) async {
      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /meters/by-account/12'] = (_) => {
            'account_id': 12,
            'account_number': '0077-1',
            'location_id': 10,
            'total': 2,
            'expiring_count': 0,
            'expired_count': 1,
            'items': [
              _sampleMeterJson(
                id: 101,
                serial: 'HVS-01',
                verificationStatus: 'ok',
                gisMeterNumber: 'GIS-101',
                latestT1: '120.5',
              ),
              _sampleMeterJson(
                id: 102,
                serial: 'GVS-02',
                resource: 'hot_water',
                verificationStatus: 'expired',
                daysUntil: -15,
                gisMeterNumber: null,
                latestT1: '45.2',
              ),
            ],
          };
      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      // Кейс A: только чтение (canWrite=false, canAddReadings=false)
      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CashierMetersCard(
                accountId: 12,
                canWrite: false,
                canAddReadings: false,
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('HVS-01'), findsOneWidget);
      expect(find.textContaining('GVS-02'), findsOneWidget);
      expect(find.text('Поверка ОК'), findsOneWidget);
      expect(find.textContaining('Просрочена (15 дн.)'), findsOneWidget);
      expect(find.text('В ГИС'), findsOneWidget);
      expect(find.text('Нет номера ГИС'), findsOneWidget);
      expect(find.byKey(const Key('cashier_meters_add_btn')), findsNothing);
      expect(find.byKey(const Key('cashier_meter_add_reading_101')), findsNothing);
      expect(find.byKey(const Key('cashier_meter_actions_101')), findsNothing);

      // Кейс B: полные права (canWrite=true, canAddReadings=true)
      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CashierMetersCard(
                accountId: 12,
                canWrite: true,
                canAddReadings: true,
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('cashier_meters_add_btn')), findsOneWidget);
      expect(find.byKey(const Key('cashier_meter_add_reading_101')), findsOneWidget);
      expect(find.byKey(const Key('cashier_meter_actions_101')), findsOneWidget);
    });

    testWidgets('Исправление месяца считается от предыдущего периода', (tester) async {
      final now = DateTime.now();
      final month = MeterUiHelper.toIsoDate(DateTime(now.year, now.month));
      final last = MeterUiHelper.toIsoDate(DateTime(now.year, now.month - 1));
      final json = _sampleMeterJson(latestT1: '120');
      final resource = json['resources'].first;
      resource['latest_value']['period'] = month;
      resource['base_value_t1'] = '50';
      resource['previous_for_period'] = month;
      resource['previous_value'] = {
        'meter_resource_id': 1010,
        'period': last,
        'reading_date': last,
        'value_t1': '100',
        'reading_type': 'control',
      };
      final meter = MeterModel.fromJson(json);
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: MeterReadingSheet(meter: meter)),
        ),
      ));
      final field = find.byKey(const Key('meter_reading_t1_field'));
      await tester.enterText(field, '125');
      await tester.pump();
      expect(find.textContaining('25 м³'), findsOneWidget);
      await tester.enterText(field, '115');
      await tester.pump();
      expect(find.textContaining('15 м³'), findsOneWidget);
      expect(find.byKey(const Key('meter_reading_error_banner')), findsNothing);
      final first = MeterResourceModel.fromJson({
        ...Map<String, dynamic>.from(resource),
        'previous_value': null,
        'effective_unit_code': '112',
        'effective_unit_label': null,
      });
      expect(first.previousReading(now).t1, isNull);
      expect(first.shortUnit, 'л');
    });

    test('Прошлый месяц выбирается с учётом контрольного, базы и ресурса', () {
      final json = _sampleMeterJson();
      final raw = json['resources'].first;
      raw['base_reading_date'] = '2026-08-10';
      raw['previous_for_period'] = '2026-12-01';
      final res = MeterModel.fromJson(json).primaryResource!;
      final rows = [
        for (final (type, value, id) in [
          ('control', '250', 222),
          ('current', '130', 1010),
          ('control', '125', 1010),
        ])
          MeterValueModel.fromJson({
            'meter_resource_id': id,
            'period': '2026-09-01',
            'reading_type': type,
            'value_t1': value,
          }),
      ];
      expect(res.previousReading(DateTime(2026, 10), history: rows).t1, '125');
      expect(res.previousReading(DateTime(2026, 8), history: rows).t1, '100');
      expect(res.previousReading(DateTime(2026, 7), history: rows).t1, isNull);
    });

    testWidgets('MeterReadingSheet calculates live Δ, blocks decrease, unlocks via rollover and sends payload', (tester) async {
      final adapter = _MockAdapter();
      Map<String, dynamic>? postedBody;
      adapter.jsonHandlers['POST /meters/101/values'] = (opts) {
        postedBody = Map<String, dynamic>.from(opts.data as Map);
        return {
          'id': 500,
          'meter_id': 101,
          'meter_resource_id': 1010,
          'resource': 'cold_water',
          'period': '2026-11-01',
          'reading_date': '2026-11-20',
          'reading_type': 'current',
          'value_t1': postedBody!['value_t1'],
          'delta_t1': '35',
          'is_rollover': postedBody!['is_rollover'],
          'source': 'cashier',
          'status': 'active',
        };
      };
      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      final meter = MeterModel.fromJson(_sampleMeterJson(
        id: 101,
        serial: 'ROLL-1',
        latestT1: '99980',
        digitCapacity: 5,
      ));

      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          home: Scaffold(
            body: MeterReadingSheet(meter: meter, source: 'cashier'),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final submitFinder = find.byKey(const Key('meter_reading_submit_btn'));
      FilledButton submitBtn() => tester.widget<FilledButton>(submitFinder);

      // 1) Нормальное показание больше прошлого: 99990,5 → Δ = 10,5
      await tester.enterText(find.byKey(const Key('meter_reading_t1_field')), '99990,5');
      await tester.pump();
      expect(find.byKey(const Key('meter_reading_delta_box')), findsOneWidget);
      expect(find.textContaining('10,5 м³'), findsOneWidget);
      expect(submitBtn().onPressed, isNotNull);

      // 2) Снижение показания (15 < 99980) без галочки rollover → блок + баннер
      await tester.enterText(find.byKey(const Key('meter_reading_t1_field')), '15');
      await tester.pump();
      expect(find.byKey(const Key('meter_reading_error_banner')), findsOneWidget);
      expect(submitBtn().onPressed, isNull);

      // 3) Включаем «Переход через 0» (разрядность 5 уже предзаполнена) → Δ = 35 и кнопка активна!
      await tester.ensureVisible(find.byKey(const Key('meter_reading_rollover_checkbox')));
      await tester.tap(find.byKey(const Key('meter_reading_rollover_checkbox')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('meter_reading_error_banner')), findsNothing);
      expect(find.textContaining('35 м³'), findsOneWidget);
      expect(submitBtn().onPressed, isNotNull);

      await tester.ensureVisible(submitFinder);
      await tester.tap(submitFinder);
      await tester.pumpAndSettle();

      expect(postedBody, isNotNull);
      expect(postedBody!['value_t1'], '15');
      expect(postedBody!['is_rollover'], isTrue);
      expect(postedBody!['digit_capacity'], 5);
      expect(postedBody!['source'], 'cashier');
    });

    testWidgets('MeterReadingSheet enforces expired verification confirmation and 2-tariff T1+T2', (tester) async {
      final adapter = _MockAdapter();
      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      final meter = MeterModel.fromJson(_sampleMeterJson(
        id: 202,
        serial: 'EE-2T',
        resource: 'electricity',
        tariffCount: 2,
        verificationStatus: 'expired',
        daysUntil: -10,
        latestT1: '100',
        latestT2: '50',
      ));

      await tester.pumpWidget(ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          home: Scaffold(
            body: MeterReadingSheet(meter: meter, source: 'cashier'),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      FilledButton submitBtn() =>
          tester.widget<FilledButton>(find.byKey(const Key('meter_reading_submit_btn')));

      // Вводим только Т1 — Т2 пусто → кнопка disabled
      await tester.enterText(find.byKey(const Key('meter_reading_t1_field')), '120');
      await tester.pump();
      expect(submitBtn().onPressed, isNull);

      // Вводим Т2 → живой Δ = 20 + 10 = 30, но поверка просрочена и не подтверждена → всё ещё disabled
      await tester.enterText(find.byKey(const Key('meter_reading_t2_field')), '60');
      await tester.pump();
      expect(find.textContaining('30 кВт·ч'), findsOneWidget);
      expect(submitBtn().onPressed, isNull);

      // Подтверждаем просроченную поверку → кнопка активна!
      await tester.tap(find.byKey(const Key('meter_reading_expired_confirm')));
      await tester.pump();
      expect(submitBtn().onPressed, isNotNull);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════
  // 4. Интеграция в CashierDetailScreen: скрытие без права, чип и WS-изоляция
  // ═══════════════════════════════════════════════════════════════════════

  group('CashierDetailScreen meters integration & WS isolation', () {
    testWidgets('hides CashierMetersCard when meter.read permission is absent', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /payment-documents/77/details'] =
          (_) => _sampleCashierDetails();
      adapter.jsonHandlers['GET /import/xls-details/12'] = (_) => const [];
      adapter.jsonHandlers['GET /payment-documents/77/operations'] = (_) => {
            'doc_id': 77,
            'count': 0,
            'total': 0,
            'limit': 200,
            'offset': 0,
            'truncated': false,
            'operations': const [],
          };
      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;

      await tester.pumpWidget(ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          outboxActorScopeProvider.overrideWithValue(
            const OutboxActorScope(organizationId: 1, userId: 1),
          ),
          outboxSyncActivityProvider.overrideWith(
            (_) => const Stream<OutboxSyncActivity>.empty(),
          ),
          permissionStateProvider.overrideWith(
            () => _StubPermNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.accountCreate: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('cashier_meters_card')), findsNothing);
      expect(find.byKey(const Key('cashier_header_meters_chip')), findsNothing);
      expect(
        adapter.calls.where((c) => c.path.contains('/meters/')),
        isEmpty,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });

    testWidgets('WS meter_value update refreshes CashierMetersCard & header chip WITHOUT resetting typed payment sum', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      var currentT1 = '120.5';
      var detailsFetchCount = 0;
      var metersFetchCount = 0;

      final adapter = _MockAdapter();
      adapter.jsonHandlers['GET /payment-documents/77/details'] = (_) {
        detailsFetchCount++;
        return _sampleCashierDetails();
      };
      adapter.jsonHandlers['GET /import/xls-details/12'] = (_) => const [];
      adapter.jsonHandlers['GET /payment-documents/77/operations'] = (_) => {
            'doc_id': 77,
            'count': 0,
            'total': 0,
            'limit': 200,
            'offset': 0,
            'truncated': false,
            'operations': const [],
          };
      adapter.jsonHandlers['POST /payment-documents/77/preview-operation'] =
          (_) => {
                'operation': 'pay_smart',
                'doc_id': 77,
                'period_date': '2026-10-01',
                'period_label': 'Октябрь 2026',
                'is_archived_period': false,
                'latest_doc_id': 77,
                'latest_period_label': 'Октябрь 2026',
                'can_apply': true,
                'services_diff': const [],
                'totals_diff': {
                  'old_debt_end': 1500.0,
                  'new_debt_end': 266.0,
                  'delta_debt_end': -1234.0,
                  'old_paid': 0.0,
                  'new_paid': 1234.0,
                  'total_applied': 1234.0,
                  'overpayment_amount': 0.0,
                  'capped_excess': 0.0,
                },
                'covered_periods': const [],
                'affected_future_periods': const [],
              };
      adapter.jsonHandlers['GET /meters/by-account/12'] = (_) {
        metersFetchCount++;
        return {
          'account_id': 12,
          'account_number': '0077-1',
          'location_id': 10,
          'total': 2,
          'expiring_count': 1,
          'expired_count': 0,
          'items': [
            _sampleMeterJson(
              id: 101,
              serial: 'WS-01',
              verificationStatus: 'ok',
              latestT1: currentT1,
            ),
            _sampleMeterJson(
              id: 102,
              serial: 'WS-02',
              resource: 'hot_water',
              verificationStatus: 'expiring',
              daysUntil: 20,
              latestT1: '55',
            ),
          ],
        };
      };

      final dio = Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;
      final bus = RealtimeEventBus();
      addTearDown(bus.dispose);

      await tester.pumpWidget(ProviderScope(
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
          permissionStateProvider.overrideWith(
            () => _StubPermNotifier(const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.accountRead: true,
                PermissionKey.accountCreate: true,
                PermissionKey.meterRead: true,
                PermissionKey.meterReadings: true,
                PermissionKey.meterWrite: true,
              },
            )),
          ),
        ],
        child: const MaterialApp(home: CashierDetailScreen(docId: 77)),
      ));
      await tester.pumpAndSettle();

      // 1) Карточка ПУ и чип в шапке видны; левая колонка остаётся фиксированной!
      expect(find.byKey(const Key('cashier_fixed_left_column')), findsOneWidget);
      expect(find.byKey(const Key('cashier_meters_card')), findsOneWidget);
      expect(find.byKey(const Key('cashier_header_meters_chip')), findsOneWidget);
      expect(find.text('ИПУ: 2 · ⚠ поверка'), findsOneWidget);
      expect(find.textContaining('120,5 м³'), findsOneWidget);
      expect(detailsFetchCount, 1);
      expect(metersFetchCount, 1);

      // 2) Кассир вводит сумму оплаты 1234 в поле оплаты.
      final amountField = find.byKey(const Key('cashier_smart_amount_field'));
      await tester.enterText(amountField, '1234');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(amountField).controller?.text,
        '1234',
      );

      // 3) Приходит WS-событие meter_value по этому лицевому счёту (жилец передал 135,75).
      currentT1 = '135.75';
      bus.publish(RealtimeDomainEvent(
        entityType: 'meter_value',
        action: RealtimeAction.create,
        rawAction: 'create',
        entityId: '999',
        entityIdInt: 999,
        parentType: 'account',
        parentId: 12,
        entityData: const {'meter_id': 101, 'value_t1': '135.75'},
        receivedAt: DateTime.now(),
      ));

      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      // 4) Карточка ПУ обновилась (135,75 м³), НО детали ПД НЕ перезагружались
      //    и введённая кассиром сумма «1234» осталась нетронутой!
      expect(metersFetchCount, 2);
      expect(detailsFetchCount, 1);
      expect(find.textContaining('135,75 м³'), findsOneWidget);
      expect(
        tester.widget<TextField>(amountField).controller?.text,
        '1234',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    });
  });
}
