import 'package:flutter/material.dart';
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
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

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
