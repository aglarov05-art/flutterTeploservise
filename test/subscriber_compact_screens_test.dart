import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/accounts_list_screen.dart';
import 'package:teploservice_flutter/screens/accounts_mass_screen.dart';
import 'package:teploservice_flutter/screens/debt_notices_screen.dart';
import 'package:teploservice_flutter/screens/meters/meter_bulk_readings_screen.dart';
import 'package:teploservice_flutter/screens/meters/meters_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  final bool full;
  _Permissions(this.full);

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.accountRead: true,
      PermissionKey.meterRead: true,
      PermissionKey.accountUpdate: full,
      PermissionKey.accountCreate: full,
      PermissionKey.accountDelete: full,
      PermissionKey.meterWrite: full,
      PermissionKey.meterReadings: full,
      PermissionKey.meterGisExchange: full,
      PermissionKey.meterSettings: full,
      PermissionKey.announcementCreate: full,
    },
  );
}

void main() {
  late FakeAdapter api;
  const number = '123456789012345678901';
  const address = 'Улица Академика Королёва, дом 116, корпус 4, кв. 567';
  void get(String path, Object body) =>
      api.on('GET', '/api/v1$path', (_) => FakeReply(200, body));
  setUp(() {
    api = FakeAdapter();
    final houses = [
      {'id': 1, 'name': 'Дом 1', 'apartments': 100},
    ];
    get('/locations/', houses);
    get('/accounts/bulk-generate/candidates', {'houses': houses});
    get('/accounts/', [
      {
        'id': 1,
        'account_number': number,
        'address': address,
        'fio': 'Иванов Александр Алексеевич',
        'gis_premises_number': '567',
        'phone': '+79000000000',
      },
    ]);
    get('/debt-notices/', []);
    get('/meters/stats', {});
    get('/meters/', {'items': [], 'total': 0});
    get('/meters/balance', {'location_id': 1, 'resources': []});
    get('/meters/bulk-sheet', {
      'location_id': 1,
      'location_name': 'Дом 1',
      'period': '2026-01-01',
      'scope': 'ipu',
      'rows_count': 1,
      'rows': [
        {
          'meter_id': 11,
          'meter_resource_id': 15,
          'meter_kind': 'individual',
          'serial_number': 'AB-123456789',
          'apartment': '567',
          'brand': 'Тест',
          'model': 'Электро',
          'resource': 'electricity',
          'unit_code': '245',
          'tariff_count': 3,
          'account_number': number,
          'previous': {
            'id': 21,
            'meter_id': 11,
            'meter_resource_id': 15,
            'reading_date': '2025-12-01',
            'value_t1': '100',
            'value_t2': '200',
            'value_t3': '300',
          },
        },
      ],
      'balance': [],
    });
  });
  Future<void> start(
    WidgetTester tester,
    Widget screen, {
    bool full = true,
    Size size = const Size(320, 568),
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dio = fakeDio(api);
    addTearDown(dio.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(() => _Permissions(full)),
        ],
        child: MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => screen),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть'));
    if (kIsWeb && screen is MeterBulkReadingsScreen) {
      // В Chrome обработка ответов Dio продолжается вне fakeAsync. Ждём
      // первый тариф, чтобы отличить готовую ведомость от ошибки загрузки.
      final ready = find.byKey(const Key('bulk_input_t1_15'));
      for (var i = 0; i < 20 && ready.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('Не удалось загрузить ведомость').evaluate().isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      expect(ready, findsOneWidget, reason: 'Запросы к серверу в тесте ${api.calls}');
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('В доме видно примечание квартиры без ЛС, пустые строки скрыты', (
    tester,
  ) async {
    const note = 'Помещение из базы Сбыта Махачкалатеплосервис\nнет в ГИС ЖКХ';
    get('/accounts/', [
      for (final id in [1, 2])
        {
          'id': id,
          'location_id': 1,
          'location_name': 'Дом 1',
          'account_number': null,
          'gis_premises_number': '$id-А',
          'gis_premises_type': 'Жилое помещение',
          'notes': id == 1 ? note : '   ',
        },
    ]);
    await start(tester, const AccountsListScreen(locationId: 1), full: false);
    expect(find.text('Квартира № 1-А'), findsOneWidget);
    expect(find.text('Квартира № 2-А'), findsOneWidget);
    expect(find.text(note), findsOneWidget);
    expect(find.byIcon(Icons.notes_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final full in [true, false]) {
    testWidgets(
      'Карточка ЛС на 320 показывает идентификаторы и действия по правам ($full)',
      (tester) async {
        await start(tester, const AccountsListScreen(), full: full);
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(
          find.byTooltip('Создать лицевой счёт'),
          full ? findsOneWidget : findsNothing,
        );
        for (final text in [
          'Л/С: $number',
          address,
          'Иванов Александр Алексеевич',
        ]) {
          expect(
            tester.widget<Text>(find.text(text)).overflow,
            isNot(TextOverflow.ellipsis),
          );
        }
        await tap(tester, find.byTooltip('Действия с Л/С $number'));
        expect(
          find.byKey(const Key('edit_account_1')),
          full ? findsOneWidget : findsNothing,
        );
        expect(find.byKey(const Key('account_dossier_360_1')), findsOneWidget);
      },
    );

    testWidgets('Уведомления на 320 показывают меню по правам ($full)', (
      tester,
    ) async {
      await start(tester, const DebtNoticesScreen(), full: full);
      expect(find.text('Уведомления о задолженности'), findsOneWidget);
      await tap(tester, find.byTooltip('Действия с уведомлениями'));
      expect(
        find.byKey(const Key('debt_notices_mass_send_ann_btn')),
        full ? findsOneWidget : findsNothing,
      );
      await tap(tester, find.text('Сформировать уведомления за период'));
      expect(find.textContaining('Без отправки жильцам.'), findsOneWidget);
      expect(api.requests.where((r) => r.method != 'GET'), isEmpty);
    });

    testWidgets(
      'Реестр приборов на 320 оставляет четыре вкладки и доступные команды ($full)',
      (tester) async {
        await start(tester, const MetersScreen(), full: full);
        for (final tab in ['ИПУ', 'ОДПУ', 'Поверка', 'ГИС']) {
          expect(find.text(tab).hitTestable(), findsOneWidget);
        }
        expect(
          find.text('Выбор для ГИС'),
          full ? findsOneWidget : findsNothing,
        );
        await tap(tester, find.text('Фильтры'));
        await tap(tester, find.byKey(const Key('meters_res_chip_cold_water')));
        await tap(tester, find.text('Применить'));
        expect(find.text('Фильтры (1)'), findsOneWidget);
        expect(
          api.requests
              .lastWhere((o) => o.path == '/meters/')
              .queryParameters['resource'],
          'cold_water',
        );
        await tap(tester, find.byTooltip('Действия с приборами'));
        expect(
          find.byKey(const Key('meters_open_gis_btn')),
          full ? findsOneWidget : findsNothing,
        );
        expect(
          find.byKey(const Key('meters_open_settings_btn')),
          full ? findsOneWidget : findsNothing,
        );
      },
    );
  }

  testWidgets('Мастер квартир на 320 показывает число выбранных домов', (
    tester,
  ) async {
    await start(tester, const AccountsMassScreen());
    expect(find.text('Счета по квартирам'), findsOneWidget);
    expect(find.textContaining('ВЫБРАНО 1'), findsOneWidget);
    await tap(tester, find.text('Снять все'));
    expect(find.textContaining('ВЫБРАНО 0'), findsOneWidget);
  });

  testWidgets('Очистка ЛС показывает свежий прогноз до записи, отмена безопасна', (tester) async {
    get('/accounts/bulk-generate/candidates', {'houses': [
      {'id': 1, 'name': 'Дом 1', 'apartments': 100, 'accounts_count': 99},
    ]});
    final calls = <bool>[];
    api.on('POST', '/api/v1/accounts/clear-by-houses', (request) {
      final preview = request.data['dry_run'] as bool;
      calls.add(preview);
      return FakeReply(200, {
        'dry_run': preview, 'total': 98, 'would_delete': 70, 'kept_with_history': 28,
      });
    });
    await start(tester, const AccountsMassScreen(), size: const Size(390, 740));
    await tap(tester, find.text('Очистка'));
    await tap(tester, find.text('Только со счетами'));
    await tap(tester, find.text('Удалить'));
    expect(find.text('Было 98 → Станет 28'), findsOneWidget);
    expect(calls, [true]);
    await tap(tester, find.text('Отмена'));
    expect(calls, [true]);
    await tap(tester, find.text('Удалить'));
    await tap(tester, find.descendant(of:find.byType(AlertDialog), matching:find.text('Удалить')));
    expect(calls, [true, true, false]);
  });

  const portrait = Size(390, 844);
  const landscape = Size(844, 390);
  for (final size in [const Size(320, 568), portrait, landscape]) {
    testWidgets('Выбор для ГИС на $size сохраняет счётчик и первую строку', (
      tester,
    ) async {
      get('/meters/', {
        'items': [
          for (var i = 1; i <= 12; i++)
            {
              'id': i,
              'location_name': address,
              'meter_kind': 'individual',
              'serial_number': 'AB-1234567${80 + i}',
              'brand': 'Тест',
              'model': 'Электро',
              'resources': [
                {'id': i, 'meter_id': i, 'resource': 'electricity'},
              ],
            },
        ],
        'total': 12,
      });
      await start(tester, const MetersScreen(), size: size);
      await tester.tap(find.text('Выбор для ГИС'));
      await tester.pumpAndSettle();
      final card = find.byKey(const Key('meters_card_1'));
      await tester.tap(
        find.descendant(of: card, matching: find.byType(Checkbox)),
      );
      await tester.pumpAndSettle();
      final count = find.text('Выбрано приборов: 1');
      final button = find.byKey(const Key('meters_export_selected_btn'));
      expect(count.hitTestable(), findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(count).didExceedMaxLines,
        isFalse,
      );
      expect(button.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(count).right,
        lessThan(tester.getRect(button).left),
      );
      expect(find.textContaining('AB-123456781').hitTestable(), findsOneWidget);
      expect(tester.getRect(card).bottom, lessThanOrEqualTo(size.height));
      api.on('POST', '/api/v1/meters/gis/validate', (r) {
        return const FakeReply(200, {
          'total_checked': 1,
          'ready_count': 1,
          'valid_meter_ids': [1],
        });
      });
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.textContaining('приборы: 1 шт.'), findsOneWidget);
      final check = api.requests.singleWhere(
        (r) => r.path == '/meters/gis/validate',
      );
      expect(check.data['meter_ids'], [1]);
    });
  }

  for (final size in [const Size(320, 568), portrait, landscape]) {
    testWidgets('Дома с разными строениями видны в ведомости на $size', (
      tester,
    ) async {
      const street = 'Улица Академика Королёва, дом 116, корпус 4, строение';
      get('/locations/', [
        {'id': 1, 'name': '$street 25А'},
        {'id': 2, 'name': '$street 25Б'},
      ]);
      await start(tester, const MeterBulkReadingsScreen(), size: size);
      void checkAddress(Finder label) {
        expect(label.hitTestable(), findsOneWidget);
        expect(tester.renderObject<RenderParagraph>(label).didExceedMaxLines, isFalse);
      }

      checkAddress(find.text('$street 25А'));
      await tester.tap(find.byKey(const Key('bulk_location_dropdown')));
      await tester.pumpAndSettle();
      checkAddress(find.text('$street 25А').last);
      checkAddress(find.text('$street 25Б').last);
    });
  }

  void useTwoTariffSheet() {
    get('/meters/bulk-sheet', {
      'location_id': 1,
      'location_name': 'Дом 1',
      'period': '2026-01-01',
      'scope': 'ipu',
      'rows_count': 6,
      'rows': [
        for (var i = 0; i < 6; i++)
          {
            'meter_id': 11 + i,
            'meter_resource_id': 15 + i,
            'meter_kind': 'individual',
            'serial_number': 'AB-12345678$i',
            'apartment': '${567 + i}',
            'resource': 'electricity',
            'unit_code': '245',
            'tariff_count': 2,
            'previous': {
              'id': 21 + i,
              'meter_id': 11 + i,
              'meter_resource_id': 15 + i,
              'reading_date': '2025-12-01',
              'value_t1': '${12340 + i}',
              'value_t2': '${5671 + i}',
            },
          },
      ],
    });
  }

  for (final size in [portrait, landscape]) {
    testWidgets('Два тарифа и соседняя квартира над клавиатурой на $size', (
      tester,
    ) async {
      useTwoTariffSheet();
      await start(tester, const MeterBulkReadingsScreen(), size: size);
      final t1 = find.byKey(const Key('bulk_input_t1_15'));
      await tester.showKeyboard(t1);
      final keyboardHeight = size == portrait ? 300.0 : 180.0;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
      await tester.pumpAndSettle();

      void checkRows(int current) {
        for (final i in [current, current + 1]) {
          final row = find.byKey(Key('bulk_row_${15 + i}'));
          expect(
            tester.getRect(row).bottom,
            lessThanOrEqualTo(size.height - keyboardHeight),
          );
          expect(find.text('кв. ${567 + i}').hitTestable(), findsOneWidget);
          expect(
            find
                .textContaining('Т1 ${12340 + i} · Т2 ${5671 + i}')
                .hitTestable(),
            findsOneWidget,
          );
          for (final tariff in [1, 2]) {
            final field = find.byKey(Key('bulk_input_t${tariff}_${15 + i}'));
            expect(field.hitTestable(), findsOneWidget);
          }
        }
      }

      checkRows(0);
      await tester.enterText(t1, '12400');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      final t2 = find.byKey(const Key('bulk_input_t2_15'));
      expect(tester.widget<TextField>(t2).focusNode!.hasFocus, isTrue);
      await tester.enterText(t2, '5800');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      checkRows(1);

      final next = find.byKey(const Key('bulk_input_t1_16'));
      Future<void> move(LogicalKeyboardKey key, Finder target) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(target).focusNode!.hasPrimaryFocus, isTrue);
      }

      await move(LogicalKeyboardKey.arrowUp, t1);
      await move(LogicalKeyboardKey.tab, t2);
      await move(LogicalKeyboardKey.tab, next);
      await tester.enterText(next, '12401');
      await tester.pumpAndSettle();
      final editor = find.descendant(of: next, matching: find.byType(EditableText));
      final editing = tester.state<EditableTextState>(editor);
      tester.view.physicalSize = size.flipped;
      tester.view.viewInsets = FakeViewPadding(
        bottom: size == portrait ? 180 : 300,
      );
      await tester.pumpAndSettle();
      final active = tester.widget<TextField>(next);
      expect(tester.state<EditableTextState>(editor), same(editing));
      expect(active.focusNode!.hasPrimaryFocus, isTrue);
      expect(active.controller!.text, '12401');
      expect(next.hitTestable(), findsOneWidget);
      expect(find.text('кв. 568').hitTestable(), findsOneWidget);
      tester.testTextInput.enterText('12402');
      await tester.pumpAndSettle();
      expect(active.controller!.text, '12402');
      await move(LogicalKeyboardKey.arrowUp, t1);
      await move(LogicalKeyboardKey.arrowDown, next);
    });
  }

  testWidgets(
    'Ведомость на iPhone сохраняет разряды и фокус при повороте с клавиатурой',
    (tester) async {
      useTwoTariffSheet();
      const vertical = FakeViewPadding(top: 47, bottom: 34);
      tester.view
        ..viewPadding = vertical
        ..padding = vertical;
      await start(
        tester,
        const MeterBulkReadingsScreen(),
        size: portrait,
        theme: AppTheme.lightTheme,
      );
      final t1 = find.byKey(const Key('bulk_input_t1_15'));
      final t2 = find.byKey(const Key('bulk_input_t2_15'));
      final nextFlat = find.byKey(const Key('bulk_input_t1_16'));
      final previous = find.byKey(const Key('bulk_keyboard_previous'));
      final next = find.byKey(const Key('bulk_keyboard_next'));
      final done = find.byKey(const Key('bulk_keyboard_done'));

      void checkVisible(Finder target) {
        expect(target.hitTestable(), findsOneWidget);
        final rect = tester.getRect(target);
        final view = tester.view;
        expect(rect.left, greaterThanOrEqualTo(view.padding.left));
        expect(
          rect.right,
          lessThanOrEqualTo(view.physicalSize.width - view.padding.right),
        );
        expect(
          rect.top,
          greaterThanOrEqualTo(tester.getBottomLeft(find.byType(AppBar)).dy),
        );
        expect(
          rect.bottom,
          lessThanOrEqualTo(view.physicalSize.height - view.viewInsets.bottom),
        );
      }

      void checkDigits() {
        // Текст контроллера остаётся верным даже при прокрутке за первую цифру.
        const reading = '12400,5';
        expect(tester.widget<TextField>(t1).controller!.text, reading);
        final editable = find.descendant(
          of: t1,
          matching: find.byType(EditableText),
        );
        final render = tester.state<EditableTextState>(editable).renderEditable;
        expect(render.offset.pixels, 0);
        final boxes = render.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: reading.length),
        );
        expect(boxes.first.left, greaterThanOrEqualTo(0));
        expect(boxes.last.right, lessThanOrEqualTo(render.size.width));
      }

      Future<void> move(Finder button, Finder target) async {
        expect(button.hitTestable(), findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(target).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        checkVisible(target);
      }

      expect(next, findsNothing);
      await tester.showKeyboard(t1);
      tester.view
        ..padding = const FakeViewPadding(top: 47)
        ..viewInsets = const FakeViewPadding(bottom: 307);
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('12400,5');
      await tester.pumpAndSettle();
      checkDigits();
      expect(tester.widget<IconButton>(previous).onPressed, isNull);

      // iOS может сообщить новый размер окна раньше высоты клавиатуры.
      tester.view
        ..physicalSize = landscape
        ..viewPadding = const FakeViewPadding(left: 47, right: 47, bottom: 21)
        ..padding = const FakeViewPadding(left: 47, right: 47);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 164);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(t1).focusNode!.hasPrimaryFocus, isTrue);
      checkDigits();
      checkVisible(t1);
      checkVisible(find.text('кв. 567'));
      await move(next, t2);
      tester.testTextInput.enterText('5800');
      await tester.pumpAndSettle();
      checkDigits();
      for (final target in [
        find.text('кв. 567'),
        find.textContaining('Т1 12340 · Т2 5671'),
        t1,
        t2,
        find.text('Δ 189,5'),
      ]) {
        checkVisible(target);
      }
      await move(next, nextFlat);
      await move(previous, t2);
      await move(previous, t1);

      tester.view
        ..physicalSize = portrait
        ..viewPadding = vertical
        ..padding = const FakeViewPadding(top: 47);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 307);
      await tester.pumpAndSettle();
      checkDigits();
      const longReading = '123456789012345,1234567';
      tester.testTextInput.enterText(longReading);
      await tester.pumpAndSettle();
      checkVisible(find.byKey(const Key('bulk_full_t1_15')));
      final full = find.text('Т1 $longReading');
      expect(
        tester.renderObject<RenderParagraph>(full).didExceedMaxLines,
        isFalse,
      );

      await tester.tap(done);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      tester.view
        ..padding = vertical
        ..viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(done, findsNothing);
      expect(tester.widget<TextField>(t1).controller!.text, longReading);
      expect(tester.widget<TextField>(t2).controller!.text, '5800');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final width in [320.0, 390.0, 430.0]) {
    testWidgets('Три тарифа видны на $width, выход защищён при вводе', (
      tester,
    ) async {
      await start(
        tester,
        const MeterBulkReadingsScreen(),
        size: Size(width, 740),
      );
      expect(find.text('кв. 567'), findsOneWidget);
      expect(find.textContaining('AB-123456789'), findsOneWidget);
      for (var i = 1; i <= 3; i++) {
        final input = find.byKey(Key('bulk_input_t${i}_15'));
        final rect = tester.getRect(input);
        expect(rect.left, greaterThan(8));
        expect(rect.right, lessThan(width - 8));
        await tester.enterText(input, '${i * 100 + 10}');
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const Key('bulk_delta_15')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Остаться'));
      await tap(tester, find.byType(BackButton));
      if (width == 320) {
        await tap(tester, find.text('Выйти без сохранения'));
        expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
      } else {
        bool ok = false;
        api.on(
          'POST',
          '/api/v1/meters/values/bulk',
          (r) => FakeReply(200, {
            'period': r.data['period'],
            'saved_count': ok ? 1 : 0,
            'error_count': ok ? 0 : 1,
            'results': [
              {
                'index': 0,
                'meter_id': 11,
                'meter_resource_id': 15,
                'status': ok ? 'saved' : 'error',
                'message': 'Проверьте ввод',
              },
            ],
          }),
        );
        await tap(tester, find.text('Сохранить и выйти'));
        expect(find.text('Ведомость'), findsOneWidget);
        expect(find.text('Проверьте ввод'), findsOneWidget);
        ok = true;
        await tap(tester, find.byType(BackButton));
        await tap(tester, find.text('Сохранить и выйти'));
        final item = api.requests
            .lastWhere((r) => r.method == 'POST')
            .data['items']
            .single;
        expect(
          [item['value_t1'], item['value_t2'], item['value_t3']],
          ['110', '210', '310'],
        );
      }
      expect(find.text('Открыть'), findsOneWidget);
    });
  }
}
