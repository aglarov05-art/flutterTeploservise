import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/gis_details_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/entrance_assignment_screen.dart';
import 'package:teploservice_flutter/screens/house_structure_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.announcementCreate: true,
      PermissionKey.accountUpdate: true,
    },
  );
}

void main() {
  const address = 'Улица Академика Королёва, дом 116, корпус 4';
  const assignment = EntranceAssignmentScreen(
    locationId: 42,
    houseName: address,
    entrances: [
      Entrance(locationId: 42, number: '1'),
      Entrance(locationId: 42, number: '2'),
    ],
  );
  late FakeAdapter api;
  List<Map> bodies() => api.requests
      .where((r) => r.method == 'POST')
      .map((r) => r.data as Map)
      .toList();
  Future<void> start(
    WidgetTester tester,
    Widget screen, {
    double width = 320,
  }) async {
    tester.view.physicalSize = Size(width, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    api = FakeAdapter();
    for (final path in ['entrances', 'lifts']) {
      api.on(
        'GET',
        '/api/v1/gis/details/$path',
        (_) => const FakeReply(200, []),
      );
    }
    api.on(
      'GET',
      '/api/v1/locations/42/computed-stats',
      (_) => const FakeReply(200, {'living_count': 45}),
    );
    api.on(
      'POST',
      '/api/v1/accounts/assign-entrances',
      (r) => FakeReply(200, {
        'updated': 20,
        'kept': 25,
        'blocked_by_filled': r.data['overwrite'] == true ? 0 : 3,
        'without_entrance': 0,
        'dry_run': r.data['dry_run'],
        'by_entrance': [
          {'entrance': '1', 'count': 20},
        ],
      }),
    );
    final dio = fakeDio(api);
    addTearDown(dio.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          permissionStateProvider.overrideWith(_Permissions.new),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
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

  Future<void> tap(WidgetTester tester, String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('Адрес дома остаётся целиком при прокрутке на 320', (
    tester,
  ) async {
    await start(
      tester,
      const HouseStructureScreen(locationId: 42, houseName: address),
    );
    final initial = tester.getTopLeft(find.text(address));
    expect(tester.widget<Text>(find.text(address)).maxLines, isNull);
    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -190),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text(address)), initial);
    expect(find.text('Подъезды и лифты'), findsOneWidget);
  });

  for (final width in [320.0, 390.0]) {
    testWidgets('Адрес и подписи полей при масштабе 125% на $width', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.25;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const fullAddress = '$address, строение 25Б';
      await start(
        tester,
        const HouseStructureScreen(locationId: 42, houseName: fullAddress),
        width: width,
      );
      final label = find.text(fullAddress);
      final initial = tester.getRect(label);
      expect(
        tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
        isFalse,
      );
      await tester.tap(find.byTooltip('Добавить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Квартиры по подъездам').last);
      await tester.pumpAndSettle();
      await tap(tester, 'Разбить поровну');
      expect(tester.getRect(label), initial);
      for (final text in ['Подъезд', 'с кв.', 'по кв.']) {
        final fieldLabel = find.text(text).first;
        expect(
          tester.renderObject<RenderParagraph>(fieldLabel).didExceedMaxLines,
          isFalse,
        );
        expect(tester.getRect(fieldLabel).top, greaterThan(initial.bottom));
        expect(tester.getRect(fieldLabel).bottom, lessThan(568));
      }
    });
  }

  testWidgets('Неполная строка не игнорируется, предыдущие итоги исчезают', (
    tester,
  ) async {
    await start(tester, assignment);
    expect(
      tester.getTopLeft(find.text('Распределить')).dy,
      greaterThan(tester.getTopLeft(find.text('Посчитать')).dy),
    );
    await tap(tester, 'Разбить поровну');
    await tap(tester, 'Проверить');
    expect(bodies().single['dry_run'], true);
    expect(bodies().single['groups'][0]['range_to'], 23);
    expect(find.textContaining('Предпросмотр'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '');
    await tester.pumpAndSettle();
    expect(find.textContaining('Предпросмотр'), findsNothing);
    await tap(tester, 'Проверить');
    expect(find.textContaining('Строка 2.'), findsOneWidget);
    expect(bodies(), hasLength(1));
  });

  testWidgets(
    'Автоматическое распределение запрашивает подтверждение и допускает отмену',
    (tester) async {
      await start(tester, assignment, width: 360);
      await tap(tester, 'Распределить');
      expect(bodies().single['auto'], true);
      expect(bodies().single['dry_run'], true);
      expect(find.textContaining(address), findsNWidgets(2));
      expect(find.textContaining('лицевых счетов — 20'), findsOneWidget);
      await tap(tester, 'Отмена');
      await tap(tester, 'Проверить с перезаписью');
      expect(bodies().last['overwrite'], true);
      expect(bodies().every((r) => r['dry_run'] == true), isTrue);
    },
  );

  testWidgets('Запись выполняется по тем же диапазонам и с явной перезаписью', (
    tester,
  ) async {
    await start(tester, assignment);
    await tap(tester, 'Разбить поровну');
    await tap(tester, 'Проверить');
    await tap(tester, 'Перезаписывать заполненный подъезд');
    expect(find.textContaining('Предпросмотр'), findsNothing);
    await tap(tester, 'Проставить');
    expect(find.textContaining('Подъезд 2 · кв. 24–45'), findsWidgets);
    expect(bodies().last['dry_run'], true);
    await tap(tester, 'Сохранить с перезаписью');
    expect(bodies(), hasLength(3));
    expect(bodies().last, {...bodies()[1], 'dry_run': false});
    expect(bodies().last['overwrite'], true);
    expect(find.text('Готово'), findsOneWidget);
  });
}
