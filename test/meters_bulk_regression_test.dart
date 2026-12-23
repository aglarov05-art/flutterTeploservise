import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/meters/meter_bulk_readings_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.meterRead: true,
      PermissionKey.meterReadings: true,
    },
  );
}

class _Api implements HttpClientAdapter {
  final completeSave = Completer<void>();
  final completeReload = Completer<void>();
  int sheets = 0;
  int houses = 1;
  String? sent;
  String? sentPeriod;
  bool rolloverCase = false;
  int resourceId = 15;
  Map<String, dynamic>? individualRequest;
  Map<String, dynamic>? individualResult;
  Map<String, dynamic> responseOverrides = {};

  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<List<int>>? stream,
    Future<void>? cancel,
  ) async {
    Object data;
    if (o.path == '/locations/') {
      final all = List.generate(
        houses,
        (i) => {'id': i + 1, 'name': 'Дом ${i + 1}'},
      );
      final skip = int.tryParse('${o.queryParameters["skip"]}') ?? 0;
      final limit = int.tryParse('${o.queryParameters["limit"]}') ?? 100;
      data = all.skip(skip).take(limit).toList();
    } else if (o.path == '/meters/bulk-sheet') {
      if (++sheets > 1) await completeReload.future;
      data = {
        'location_id': 1,
        'location_name': 'Дом 1',
        'period': o.queryParameters['period'],
        'scope': 'ipu',
        'rows_count': rolloverCase ? 2 : 1,
        'rows': [
          {
            'meter_id': 11,
            'meter_resource_id': 15,
            'meter_kind': 'individual',
            'serial_number': 'TEST-11',
            'brand': 'Тест',
            'model': 'Литры',
            'resource': 'cold_water',
            'unit_code': '112',
            'tariff_count': 1,
            'account_number': '001',
            if (rolloverCase) 'digit_capacity': 5,
            if (individualResult != null) 'current': individualResult,
            'previous': {
              'id': 21,
              'meter_id': 11,
              'meter_resource_id': 15,
              'reading_date': '2026-10-20',
              'value_t1': rolloverCase ? '99999' : '100',
            },
          },
          if (rolloverCase)
            {
              'meter_id': 11,
              'meter_resource_id': 16,
              'resource': 'hot_water',
              'serial_number': 'TEST-11',
              'tariff_count': 1,
            },
        ],
        'balance': [],
      };
    } else if (o.path == '/meters/11') {
      data = {
        'id': 11,
        'serial_number': 'TEST-11',
        'digit_capacity': 5,
        'resources': [
          {'id': 16, 'resource': 'hot_water', 'is_primary': true},
          {
            'id': resourceId,
            'resource': 'cold_water',
            'latest_value': {'value_t1': '1'},
          },
        ],
      };
    } else if (o.path == '/meters/11/values' && o.method == 'POST') {
      individualRequest = o.data;
      data = individualResult = {
        ...individualRequest!,
        'id': 70,
        'meter_id': 11,
        'delta_t1': '6',
        ...responseOverrides,
      };
    } else if (o.path == '/meters/values/bulk') {
      sent = o.data['items'][0]['value_t1'];
      sentPeriod = o.data['period'];
      await completeSave.future;
      data = {
        'period': o.data['period'],
        'saved_count': 1,
        'error_count': 0,
        'results': [
          {
            'index': 0,
            'meter_id': 11,
            'meter_resource_id': 15,
            'status': 'saved',
            'value_id': 70,
          },
        ],
      };
    } else if (o.path == '/meters/balance') {
      data = {'location_id': 1, 'resources': []};
    } else {
      throw StateError(o.path);
    }
    return ResponseBody.fromString(
      jsonEncode(data),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }
}

Future<_Api> _openSheet(
  WidgetTester tester, {
  int houses = 1,
  bool rolloverCase = false,
}) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final api = _Api()
    ..houses = houses
    ..rolloverCase = rolloverCase;
  if (rolloverCase) api.completeReload.complete();
  final dio = Dio()..httpClientAdapter = api;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(dio),
        permissionStateProvider.overrideWith(_Permissions.new),
      ],
      child: MaterialApp(
        home: MeterBulkReadingsScreen(
          initialPeriod: rolloverCase ? DateTime(2026, 11) : null,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('bulk_input_t1_15')), findsOneWidget);
  return api;
}

void main() {
  final field = find.byKey(const Key('bulk_input_t1_15'));
  final save = find.byKey(const Key('bulk_save_btn'));
  final other = find.byKey(const Key('bulk_input_t1_16'));
  final rollover = find.byKey(const Key('bulk_rollover_btn_15'));
  final submit = find.byKey(const Key('meter_reading_submit_btn'));

  Future<void> startRollover(WidgetTester tester) async {
    await tester.enterText(other, '42');
    await tester.enterText(field, '00005');
    await tester.pumpAndSettle();
    await tester.tap(rollover);
    await tester.pumpAndSettle();
  }

  Future<void> confirmRollover(WidgetTester tester) async {
    final checkbox = find.byKey(const Key('meter_reading_rollover_checkbox'));
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Переход через 0 сохраняет месяц, дату, тип, ресурс и соседний черновик',
    (tester) async {
      final api = await _openSheet(tester, rolloverCase: true);
      await tester.tap(find.text('Текущие'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Контрольные').last);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Дата: '));
      await tester.pumpAndSettle();
      final today = DateTime.now();
      final day = today.day == 2 ? 3 : 2;
      await tester.tap(find.text('$day').last);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await startRollover(tester);
      expect(find.textContaining('Ведомость · Ноябрь 2026'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      final input = find.byKey(const Key('meter_reading_t1_field'));
      expect(tester.widget<TextField>(input).controller!.text, '00005');
      expect(tester.widget<FilledButton>(submit).onPressed, isNull);
      await confirmRollover(tester);
      expect(api.individualRequest, {
        'meter_resource_id': 15,
        'resource': 'cold_water',
        'period': '2026-11-01',
        'reading_date': DateTime(
          today.year,
          today.month,
          day,
        ).toIso8601String().split('T').first,
        'reading_type': 'control',
        'value_t1': '5',
        'digit_capacity': 5,
        'source': 'api',
        'is_rollover': true,
      });
      expect(api.sheets, 2);
      expect(tester.widget<TextField>(other).controller!.text, '42');
      expect(find.text('✓ Сохранено'), findsOneWidget);
      expect(find.text('Δ 6'), findsOneWidget);
      expect(rollover, findsNothing);
      await tester.enterText(field, '6');
      await tester.pump();
      expect(rollover, findsOneWidget);
      expect(find.text('✓ Сохранено'), findsNothing);
    },
  );

  testWidgets('Смена идентификатора ресурса блокирует подмену показания', (
    tester,
  ) async {
    final api = await _openSheet(tester, rolloverCase: true);
    api.resourceId = 17;
    await startRollover(tester);
    expect(submit, findsNothing);
    expect(api.individualRequest, isNull);
    expect(find.textContaining('Ресурс прибора изменился'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, '00005');
    expect(tester.widget<TextField>(other).controller!.text, '42');
  });

  testWidgets('Отмена индивидуального ввода не заменяет черновики', (
    tester,
  ) async {
    final api = await _openSheet(tester, rolloverCase: true);
    await startRollover(tester);
    await tester.enterText(
      find.byKey(const Key('meter_reading_t1_field')),
      '7',
    );
    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await tester.pumpAndSettle();
    expect(api.individualRequest, isNull);
    expect(tester.widget<TextField>(field).controller!.text, '00005');
    expect(tester.widget<TextField>(other).controller!.text, '42');
    expect(tester.widget<TextButton>(rollover).onPressed, isNotNull);
  });

  for (final mismatch in [
    {'meter_resource_id': 16},
    {'reading_date': '2000-01-02'},
    {'period': '2026-10-01'},
  ]) {
    testWidgets('Чужой ответ ${mismatch.keys.single} не подтверждает строку', (
      tester,
    ) async {
      final api = await _openSheet(tester, rolloverCase: true);
      api.responseOverrides = mismatch;
      await startRollover(tester);
      await confirmRollover(tester);
      expect(api.individualRequest, isNotNull);
      expect(
        find.textContaining('Ответ не соответствует строке'),
        findsOneWidget,
      );
      expect(find.text('✓ Сохранено'), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, '00005');
      expect(tester.widget<TextField>(other).controller!.text, '42');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      api.individualResult = null;
      await tester.tap(find.text('Ведомость изменилась. Повторить загрузку'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Ответ не соответствует строке'),
        findsNothing,
      );
      expect(tester.widget<TextField>(field).controller!.text, '00005');
      expect(tester.widget<TextField>(other).controller!.text, '42');
      expect(tester.widget<TextButton>(rollover).onPressed, isNotNull);
    });
  }
  testWidgets('⌘+Enter сохраняет введённое показание через обычную ведомость', (tester) async {
    final api = await _openSheet(tester);
    await tester.enterText(field, '136');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.sent, '136');
    api.completeSave.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
  });

  testWidgets('Правка во время сохранения остаётся несохранённой', (
    tester,
  ) async {
    final api = await _openSheet(tester);
    await tester.enterText(field, '120');
    await tester.pump();
    await tester.tap(save);
    for (int i = 0; i < 10 && api.sent == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(api.sent, '120');
    await tester.enterText(field, '125');
    api.completeSave.complete();
    await tester.pumpAndSettle();
    expect(find.text('✓ Сохранено'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, '125');
    expect(
      tester.widget<FilledButton>(save).onPressed,
      isNotNull,
      reason: '125 ещё не отправляли',
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(api.sent, '125');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
  });
  testWidgets('Нельзя отправить старые строки за новый месяц в ходе загрузки', (
    tester,
  ) async {
    final api = await _openSheet(tester);
    await tester.enterText(field, '120');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('bulk_period_btn')));
    await tester.pumpAndSettle();
    final month = DateTime.now().month == 1 ? 2 : 1;
    await tester.tap(find.byKey(ValueKey('month_picker_m_$month')));
    await tester.pumpAndSettle();
    expect(find.text('Перейти без сохранения'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(api.sheets, 1);
    expect(tester.widget<TextField>(field).controller!.text, '120');
    api.completeSave.complete();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(api.sent, '120');
    expect(DateTime.parse(api.sentPeriod!).month, DateTime.now().month);
    api.sent = null;
    await tester.enterText(field, '121');
    await tester.pump();
    await tester.tap(find.byKey(const Key('bulk_period_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('month_picker_m_$month')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Перейти без сохранения'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(api.sheets, 2);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    api.completeReload.complete();
    await tester.pumpAndSettle();
    expect(
      api.sent,
      isNull,
      reason: 'Число 121 введено в ведомость другого месяца',
    );
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.enterText(field, '130');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(api.sent, '130');
    expect(DateTime.parse(api.sentPeriod!).month, month);
  });
  testWidgets('Единица 112 отображается в литрах', (tester) async {
    await _openSheet(tester);
    final last = tester.widget<Text>(find.textContaining('Прошлое:'));
    expect(last.data, contains('100 л'));
  });
  testWidgets('Отмена смены дома восстанавливает выбор и правки', (
    tester,
  ) async {
    final api = await _openSheet(tester, houses: 2);
    await tester.enterText(field, '120');
    await tester.pumpAndSettle();
    final dropdown = find.byKey(const Key('bulk_location_dropdown'));
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Дом 2').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(api.sheets, 1);
    expect(
      find.descendant(of: dropdown, matching: find.text('Дом 1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dropdown, matching: find.text('Дом 2')),
      findsNothing,
    );
    expect(tester.widget<TextField>(field).controller!.text, '120');
  });
  testWidgets('В ведомости доступен дом со второй страницы', (tester) async {
    await _openSheet(tester, houses: 501);
    final menu = tester.widget<DropdownButton<int?>>(
      find.byWidgetPredicate((w) => w is DropdownButton<int?>),
    );
    expect(menu.items!.map((e) => e.value).toList().last, 501);
  });
}
