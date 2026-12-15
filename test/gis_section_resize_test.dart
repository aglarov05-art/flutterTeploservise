import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

class _ReadOnly extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() =>
      const PermissionSnapshot(isLoaded: true, permissions: {});
}

void main() {
  testWidgets('ГИС ЖКХ сохраняет выбранный раздел при сужении окна', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1366, 768);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          permissionStateProvider.overrideWith(_ReadOnly.new),
          gisTemplatesProvider.overrideWith((_) async => []),
        ],
        child: const MaterialApp(home: GisScreen()),
      ),
    );
    await t.pumpAndSettle();
    for (final (tab, number, name) in [
      ('paymentsAndKvit', 3, 'Квитирование'),
      ('appeals', 4, 'Обращения'),
      ('houseWorks', 5, 'Работы и акты'),
      ('meters', 6, 'Приборы учёта'),
    ]) {
      t.view.physicalSize = const Size(1366, 768);
      await t.pumpAndSettle();
      await t.tap(find.byKey(Key('gis_tab_$tab')));
      await t.pumpAndSettle();
      t.view.physicalSize = const Size(320, 568);
      await t.pumpAndSettle();
      expect(find.text('Раздел $number из 6').hitTestable(), findsOneWidget);
      expect(find.text(name).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    await t.tap(find.byTooltip('Выбрать раздел ГИС ЖКХ'));
    await t.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is PopupMenuItem), findsNWidgets(6));
    await t.tap(find.text('3. Оплаты и квитирование'));
    await t.pumpAndSettle();
    expect(find.text('Раздел 3 из 6').hitTestable(), findsOneWidget);
    expect(find.text('Квитирование').hitTestable(), findsOneWidget);
    t.view.physicalSize = const Size(1366, 768);
    await t.pumpAndSettle();
    expect(
      find.byKey(const Key('gis_tab_paymentsAndKvit')).hitTestable(),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
  });
}
