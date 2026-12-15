import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/meter_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/cashier_detail/cashier_meters_card.dart';
import 'package:teploservice_flutter/screens/meters/meter_bulk_readings_screen.dart';
import 'package:teploservice_flutter/screens/meters/meters_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/widgets/meters/meter_form_sheet.dart';
import 'package:teploservice_flutter/widgets/meters/meter_gis_exchange_sheet.dart';
import 'package:teploservice_flutter/widgets/meters/meter_help_sheet.dart';
import 'package:teploservice_flutter/widgets/meters/meter_lifecycle_dialogs.dart';
import 'package:teploservice_flutter/widgets/meters/meter_reading_sheet.dart';
import 'package:teploservice_flutter/widgets/meters/meter_settings_dialog.dart';

class _StubPermNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snap;
  _StubPermNotifier(this._snap);

  @override
  PermissionSnapshot build() => _snap;
}

class _SimpleMockAdapter implements HttpClientAdapter {
  final Map<String, dynamic Function(RequestOptions)> handlers = {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final key = '${options.method.toUpperCase()} ${options.path}';
    final fn = handlers[key];
    final body = fn != null ? fn(options) : const {};
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _sampleMeterJson({
  int id = 10,
  String serial = 'SN-12345',
  String resource = 'cold_water',
  int tariffCount = 1,
}) =>
    {
      'id': id,
      'organization_id': 1,
      'location_id': 10,
      'location_name': 'ул. Примерная, д. 10',
      'meter_kind': 'individual',
      'serial_number': serial,
      'brand': 'Бетар',
      'model': 'СХВ-15',
      'gis_meter_number': 'GIS-1001',
      'tariff_count': tariffCount,
      'status': 'active',
      'gis_sync_status': 'accepted',
      'verification_status': 'ok',
      'next_verification_date': '2030-01-01',
      'verification_interval_years': 6,
      'updated_at': '2026-12-01T10:00:00',
      'resources': [
        {
          'id': id * 10,
          'resource': resource,
          'unit_code': resource == 'electricity' ? '245' : '113',
          'is_primary': true,
          'sort_order': 0,
          'base_value_t1': '10',
          'last_value': {
            'id': id * 100,
            'meter_id': id,
            'meter_resource_id': id * 10,
            'period': '2026-11-01',
            'reading_date': '2026-11-20',
            'reading_type': 'current',
            'value_t1': '100',
            'source': 'cashier',
            'status': 'active',
          },
        },
      ],
      'accounts': [
        {
          'account_id': 50,
          'account_number': '5001',
          'apartment': '15',
          'fio': 'Иванов И.И.',
          'is_primary': true,
        },
      ],
    };

Dio _buildFullMockDio({int bulkTariffs = 1}) {
  final adapter = _SimpleMockAdapter();
  adapter.handlers['GET /locations/'] = (_) => [
        {'id': 10, 'name': 'ул. Примерная, д. 10'},
      ];
  adapter.handlers['GET /accounts/'] = (_) => {
        'items': [
          {
            'id': 50,
            'account_number': '5001',
            'fio': 'Иванов И.И.',
            'gis_premises_number': '15',
          },
        ],
      };
  adapter.handlers['GET /meters/stats'] = (_) => {
        'total': 2,
        'active': 2,
        'ipu_active': 2,
        'odpu_active': 0,
        'verification_due': 1,
        'verification_expiring': 1,
        'verification_expired': 0,
        'without_gis_number': 1,
        'gis_error': 0,
        'gis_dirty': 0,
        'gis_archive_pending': 0,
        'gis_needs_action': 1,
      };
  adapter.handlers['GET /meters/'] = (_) => {
        'total': 1,
        'limit': 50,
        'offset': 0,
        'items': [_sampleMeterJson()],
      };
  adapter.handlers['GET /meters/by-account/50'] = (_) => {
        'account_id': 50,
        'account_number': '5001',
        'location_id': 10,
        'total': 1,
        'expiring_count': 0,
        'expired_count': 0,
        'items': [_sampleMeterJson()],
      };
  adapter.handlers['GET /meters/settings'] = (_) => {
        'verification_warn_days': 60,
        'spike_multiplier': '3',
        'spike_history_months': 6,
        'resident_window_start_day': 15,
        'resident_window_end_day': 25,
        'resident_submission_enabled': true,
        'block_resident_on_expired_verification': false,
        'abs_limits': {
          'cold_water': '100',
          'hot_water': '100',
          'electricity': '2000',
          'gas': '500',
          'heat': '10',
          'wastewater': '100',
        },
      };
  adapter.handlers['GET /meters/bulk-sheet'] = (_) => {
        'location_id': 10,
        'location_name': 'ул. Примерная, д. 10',
        'period': '2026-12-01',
        'scope': 'ipu',
        'rows_count': 1,
        'rows': [
          {
            'meter_id': 10,
            'meter_resource_id': 100,
            'meter_kind': 'individual',
            'serial_number': 'SN-12345',
            'brand': 'Бетар',
            'model': 'СХВ-15',
            'resource': bulkTariffs == 1 ? 'cold_water' : 'electricity',
            'resource_label': bulkTariffs == 1 ? 'Холодная вода' : 'Электроэнергия',
            'tariff_count': bulkTariffs,
            'apartment': '15',
            'account_number': '5001',
            'verification_status': 'ok',
            'previous': {
              'id': 1,
              'meter_id': 10,
              'meter_resource_id': 100,
              'value_t1': '100',
              'reading_date': '2026-11-20',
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
            'odpu_delta': '25',
            'ipu_count': 2,
            'ipu_with_reading': 1,
            'ipu_missing': 1,
            'ipu_delta': '12',
            'diff': '13',
            'diff_pct': '52',
          },
        ],
      };
  adapter.handlers['POST /meters/gis/validate'] = (_) => {
        'mode': 'info',
        'total_checked': 1,
        'ready_count': 1,
        'error_count': 0,
        'warning_count': 0,
        'valid_meter_ids': [10],
        'invalid_meter_ids': const [],
        'by_code': const {},
        'items': const [],
      };
  adapter.handlers['GET /meters/gis/manual-actions'] = (_) => {
        'total': 0,
        'items': const [],
      };
  adapter.handlers['GET /meters/gis/batches'] = (_) => {
        'total': 0,
        'limit': 50,
        'offset': 0,
        'items': const [],
      };
  adapter.handlers['GET /meters/gis/templates'] = (_) => [
        {
          'kind': 'info',
          'title': 'Сведения о ПУ',
          'template': 'meters_info.xlsx',
          'available': true,
          'type': 'ImpMDDatav2',
          'version': '11.13.0.1',
        },
      ];
  return Dio(BaseOptions(baseUrl: ''))..httpClientAdapter = adapter;
}

const _allMeterPerms = PermissionSnapshot(
  isLoaded: true,
  permissions: {
    PermissionKey.meterRead: true,
    PermissionKey.meterWrite: true,
    PermissionKey.meterReadings: true,
    PermissionKey.meterGisExchange: true,
    PermissionKey.meterSettings: true,
  },
);

void main() {
  group('MeterHelpSheet (sections, search, checklist, desktop & mobile)', () {
    for (final size in const [Size(375, 812), Size(1280, 900)]) {
      testWidgets(
        'opens contextually on gis section, searches FAQ and switches sections at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      key: const Key('open_help_btn'),
                      onPressed: () => showMeterHelpSheet(
                        ctx,
                        initialSection: MeterHelpSection.gis,
                      ),
                      child: const Text('Открыть'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.byKey(const Key('open_help_btn')));
          await tester.pumpAndSettle();

          // Открылся сразу на разделе 5 (ГИС ЖКХ) с критическим предупреждением про Excel
          expect(find.byKey(const Key('meter_help_section_gis')), findsOneWidget);
          expect(find.textContaining('НЕ открывайте и НЕ пересохраняйте'), findsOneWidget);

          // Переключаемся на раздел 6 (Шпаргалка) — видна кнопка копирования чеклиста
          final checklistNav = find.byKey(const Key('meter_help_nav_checklist'));
          await tester.ensureVisible(checklistNav);
          await tester.tap(checklistNav);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('meter_help_section_checklist')), findsOneWidget);
          expect(find.byKey(const Key('meter_help_copy_checklist_btn')), findsOneWidget);

          // Переключаемся на раздел 7 (FAQ)
          final faqNav = find.byKey(const Key('meter_help_nav_faq'));
          await tester.ensureVisible(faqNav);
          await tester.tap(faqNav);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('meter_help_section_faq')), findsOneWidget);
          expect(find.textContaining('Нет номера ПУ в ГИС ЖКХ'), findsWidgets);
          await tester.scrollUntilVisible(
            find.textContaining('99999 → 00005'),
            200,
            scrollable: find.descendant(
              of: find.byKey(const Key('meter_help_section_faq')),
              matching: find.byType(Scrollable),
            ),
          );
          expect(find.textContaining('99999 → 00005'), findsOneWidget);

          // Живой поиск по инструкции
          await tester.enterText(
            find.byKey(const Key('meter_help_search_field')),
            '99999',
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('Найдено разделов и ответов:'), findsOneWidget);
          expect(find.textContaining('Переход через 0'), findsWidgets);

          // Поиск несуществующего слова → пустое состояние
          await tester.enterText(
            find.byKey(const Key('meter_help_search_field')),
            'абракадабра123',
          );
          await tester.pumpAndSettle();
          expect(find.text('Ничего не найдено'), findsOneWidget);
        },
      );
    }
  });

  group('MeterGisExchangeSheet dynamic tips for all 5 import kinds', () {
    testWidgets(
      'switches dynamic download guide for all 5 GIS import types without overflow (375x812)',
      (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final dio = _buildFullMockDio();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [dioProvider.overrideWithValue(dio)],
            child: const MaterialApp(
              home: Scaffold(body: MeterGisExchangeSheet()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Вкладка 1: подсказка под шаблоном и кнопкой «Скачать валидные»
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        expect(find.textContaining('НЕ открывайте и НЕ пересохраняйте'), findsOneWidget);

        // Вкладка 2: «Загрузка из ГИС» — проверяем все 5 типов импорта
        await tester.tap(find.byKey(const Key('gis_wizard_tab_import')));
        await tester.pumpAndSettle();

        final expectedPaths = <String, String>{
          'Результат импорта «Сведения о ПУ»': 'Результат импорта/экспорта файлов',
          'Результат импорта показаний ИПУ/ОДПУ': 'защиту ключевых реквизитов',
          'Экспорт сведений о ПУ (6 листов)': 'Экспортировать ПУ',
          'Экспорт показаний ПУ (Госуслуги/ГИС)': 'Экспортировать показания ПУ',
          'Экспорт объектов ЖФ / ЕЛС': 'Реестр объектов жилищного фонда',
        };

        for (final entry in expectedPaths.entries) {
          final dd = find.byKey(const Key('gis_wizard_import_kind_dropdown'));
          await tester.tap(dd);
          await tester.pumpAndSettle();
          await tester.tap(find.text(entry.key).last);
          await tester.pumpAndSettle();

          final guide = find.byKey(const Key('gis_wizard_import_guide_card'));
          expect(guide, findsOneWidget);
          expect(
            find.descendant(of: guide, matching: find.textContaining(entry.value)),
            findsOneWidget,
            reason: 'Expected guide for "${entry.key}" to contain "${entry.value}"',
          );
        }
      },
    );
  });

  group('Zero-overflow smoke across all meter screens & dialogs (375x812 & 1280x900)', () {
    for (final size in const [Size(375, 812), Size(1280, 900)]) {
      final tag = '${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('MeterFormSheet, MeterReadingSheet, Verify & Replace dialogs render cleanly ($tag)', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final dio = _buildFullMockDio();
        final meter = MeterModel.fromJson(_sampleMeterJson());

        // 1) MeterFormSheet
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [dioProvider.overrideWithValue(dio)],
            child: const MaterialApp(
              home: Scaffold(body: MeterFormSheet(defaultLocationId: 10)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        expect(find.textContaining('Точно как в паспорте прибора'), findsOneWidget);

        // 2) MeterReadingSheet
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [dioProvider.overrideWithValue(dio)],
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      key: const Key('open_reading_btn'),
                      onPressed: () => showMeterReadingSheet(ctx, meter: meter),
                      child: const Text('Внести'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open_reading_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        expect(find.textContaining('суммы в кассе и чеках не меняет'), findsOneWidget);

        // 3) MeterSettingsDialog
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [dioProvider.overrideWithValue(dio)],
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      key: const Key('open_settings_btn'),
                      onPressed: () => showMeterSettingsDialog(ctx),
                      child: const Text('Настройки'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open_settings_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        expect(find.textContaining('По умолчанию 60 дней'), findsOneWidget);

        // 4) ReplaceMeterDialog
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [dioProvider.overrideWithValue(dio)],
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      key: const Key('open_replace_btn'),
                      onPressed: () => showReplaceMeterDialog(ctx, meter: meter),
                      child: const Text('Заменить'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open_replace_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        expect(find.textContaining('Памятка по ГИС ЖКХ'), findsOneWidget);
      });

      testWidgets('Ведомость. Tab и Enter переводят фокус на следующий тариф ($tag)', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final dio = _buildFullMockDio(bulkTariffs: 3);
        addTearDown(dio.close);
        await tester.pumpWidget(ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(dio),
            permissionStateProvider.overrideWith(() => _StubPermNotifier(_allMeterPerms)),
          ],
          child: const MaterialApp(home: MeterBulkReadingsScreen()),
        ));
        await tester.pumpAndSettle();
        Finder field(int tariff) => find.byKey(Key('bulk_input_t${tariff}_100'));
        await tester.ensureVisible(field(1));
        await tester.pumpAndSettle();
        await tester.tap(field(1));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field(2)).focusNode?.hasFocus, isTrue);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field(3)).focusNode?.hasFocus, isTrue);
      });

      testWidgets('MetersScreen, MeterBulkReadingsScreen & CashierMetersCard render cleanly ($tag)', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final dio = _buildFullMockDio();

        // 1) MetersScreen
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              dioProvider.overrideWithValue(dio),
              permissionStateProvider.overrideWith(
                () => _StubPermNotifier(_allMeterPerms),
              ),
            ],
            child: const MaterialApp(home: MetersScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        expect(find.textContaining('Индивидуальные счётчики (ИПУ)'), findsOneWidget);

        // 2) MeterBulkReadingsScreen
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              dioProvider.overrideWithValue(dio),
              permissionStateProvider.overrideWith(
                () => _StubPermNotifier(_allMeterPerms),
              ),
            ],
            child: const MaterialApp(home: MeterBulkReadingsScreen()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        final keyboard = find.textContaining('Клавиатура:');
        expect(keyboard, findsOneWidget);
        final hint = tester.widget<Text>(keyboard).data!;
        // Обе клавиши переходят к следующему тарифу. Порядок их упоминания несущественен.
        expect(hint, contains('Tab'));
        expect(hint, contains('Enter'));
        expect(hint, contains('следующий тариф'));
        expect(hint, contains('↓'));
        expect(hint, contains('↑'));

        // 3) CashierMetersCard
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [dioProvider.overrideWithValue(dio)],
            child: const MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  padding: EdgeInsets.all(12),
                  child: CashierMetersCard(
                    accountId: 50,
                    locationId: 10,
                    accountNumber: '5001',
                    canWrite: true,
                    canAddReadings: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('meter_help_btn')), findsOneWidget);
        expect(find.textContaining('не сбрасывается'), findsOneWidget);
      });
    }
  });
}
