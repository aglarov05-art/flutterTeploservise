import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/widgets/map_floating_menu.dart';

void main() {
  Widget wrapApp(Widget child, {ThemeData? theme}) {
    return MaterialApp(
      theme: theme ?? AppTheme.darkTheme,
      home: Scaffold(body: child),
    );
  }

  List<MapMenuEntry> sampleEntries({
    String? updateVersion,
    VoidCallback? onProfile,
    VoidCallback? onPaymentDocs,
    VoidCallback? onIncidentReports,
    VoidCallback? onRegistryReports,
    VoidCallback? onCustomReport,
    VoidCallback? onSettings,
  }) {
    return [
      MapMenuEntry(
        icon: Icons.person_rounded,
        label: 'Профиль',
        accentColor: const Color(0xFF6C5CE7),
        onTap: onProfile ?? () {},
      ),
      MapMenuEntry(
        icon: Icons.receipt_long_outlined,
        label: 'Платёжные документы',
        accentColor: const Color(0xFFAF52DE),
        onTap: onPaymentDocs ?? () {},
      ),
      MapMenuEntry(
        icon: Icons.assignment_outlined,
        label: 'Отчёты',
        accentColor: const Color(0xFFFDAA1D),
        children: [
          MapMenuEntry(
            icon: Icons.event_note_outlined,
            label: 'По инцидентам',
            accentColor: const Color(0xFFFDAA1D),
            onTap: onIncidentReports ?? () {},
          ),
          MapMenuEntry(
            icon: Icons.assessment_outlined,
            label: 'Реестры и отчёты',
            accentColor: const Color(0xFF78909C),
            onTap: onRegistryReports ?? () {},
          ),
          MapMenuEntry(
            icon: Icons.auto_graph,
            label: 'Конструктор отчётов',
            accentColor: const Color(0xFF7C4DFF),
            onTap: onCustomReport ?? () {},
          ),
        ],
      ),
      MapMenuEntry(
        icon: Icons.settings_rounded,
        label: 'Настройки',
        updateVersion: updateVersion,
        accentColor: const Color(0xFF8E8E93),
        sectionBreakBefore: true,
        onTap: onSettings ?? () {},
      ),
    ];
  }

  for (final size in [const Size(320, 568), const Size(1200, 800)]) {
    testWidgets('Индикатор обновления ведёт к настройкам $size', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      bool open = false;
      int settingsTaps = 0;
      await tester.pumpWidget(wrapApp(
        StatefulBuilder(builder: (context, setState) => Align(
          alignment: Alignment.topRight,
          child: MapFloatingMenu(
            isOpen: open,
            onToggle: () => setState(() => open = !open),
            onClose: () => setState(() => open = false),
            entries: sampleEntries(
              updateVersion: '5.1.6',
              onSettings: () => settingsTaps++,
            ),
          ),
        )),
      ));
      final trigger = find.bySemanticsLabel('Открыть меню');
      expect(tester.getSemantics(trigger).getSemanticsData().hint,
          contains('доступно обновление 5.1.6'));
      final badge = find.byKey(const Key('map_update_badge'));
      expect(badge, findsOneWidget);
      await tester.tapAt(tester.getCenter(badge));
      await tester.pumpAndSettle();
      expect(badge, findsNothing);
      expect(find.byKey(const Key('map_settings_update_badge')), findsOneWidget);
      await tester.tap(find.text('Обновление 5.1.6'));
      await tester.pumpAndSettle();
      expect(settingsTaps, 1);
      expect(badge, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('У доступной кнопки меню одно действие, которое открывает и закрывает панель', (tester) async {
    bool open = false;
    int toggles = 0;
    await tester.pumpWidget(wrapApp(
      StatefulBuilder(builder: (context, setState) => Align(
        alignment: Alignment.topRight,
        child: MapFloatingMenu(
          isOpen: open,
          onToggle: () => setState(() {
            toggles++;
            open = !open;
          }),
          onClose: () => setState(() => open = false),
          entries: sampleEntries(),
        ),
      )),
    ));
    for (final label in ['Открыть меню', 'Закрыть меню']) {
      final finder = find.bySemanticsLabel(label);
      expect(finder, findsOneWidget);
      final node = tester.getSemantics(finder);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(find.text('Настройки'), label == 'Открыть меню' ? findsOneWidget : findsNothing);
    }
    expect(toggles, 2);
  });

  testWidgets('компактная кнопка 40x40 и закрытое меню не занимает место', (tester) async {
    bool isOpen = false;

    await tester.pumpWidget(
      wrapApp(
        StatefulBuilder(
          builder: (context, setState) => Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: MapFloatingMenu(
                isOpen: isOpen,
                onToggle: () => setState(() => isOpen = !isOpen),
                onClose: () => setState(() => isOpen = false),
                entries: sampleEntries(),
              ),
            ),
          ),
        ),
      ),
    );

    final buttonFinder = find.byKey(const ValueKey('map_floating_menu_button'));
    expect(buttonFinder, findsOneWidget);
    expect(tester.getSize(buttonFinder), const Size(44, 44));
    expect(find.byKey(const ValueKey('map_floating_menu_panel')), findsNothing);

    await tester.tap(buttonFinder);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('map_floating_menu_panel')), findsOneWidget);
    expect(find.text('Профиль'), findsOneWidget);
    expect(find.text('Платёжные документы'), findsOneWidget);
    expect(find.text('Отчёты'), findsOneWidget);
    expect(find.text('Настройки'), findsOneWidget);
  });

  testWidgets('все пункты меню выровнены по одной левой линии (без центрирования)', (tester) async {
    await tester.pumpWidget(
      wrapApp(
        Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: MapFloatingMenu(
              isOpen: true,
              onToggle: () {},
              onClose: () {},
              entries: sampleEntries(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final profileLeft = tester.getTopLeft(find.text('Профиль')).dx;
    final paymentDocsLeft = tester.getTopLeft(find.text('Платёжные документы')).dx;
    final reportsLeft = tester.getTopLeft(find.text('Отчёты')).dx;
    final settingsLeft = tester.getTopLeft(find.text('Настройки')).dx;

    expect(profileLeft, closeTo(paymentDocsLeft, 0.5));
    expect(reportsLeft, closeTo(paymentDocsLeft, 0.5));
    expect(settingsLeft, closeTo(paymentDocsLeft, 0.5));

    final iconProfileLeft = tester.getTopLeft(find.byIcon(Icons.person_rounded)).dx;
    final iconPaymentDocsLeft = tester.getTopLeft(find.byIcon(Icons.receipt_long_outlined)).dx;
    final iconSettingsLeft = tester.getTopLeft(find.byIcon(Icons.settings_rounded)).dx;
    expect(iconProfileLeft, closeTo(iconPaymentDocsLeft, 0.5));
    expect(iconSettingsLeft, closeTo(iconPaymentDocsLeft, 0.5));

    // Шевроны у 3 обычных пунктов (Профиль, ПД, Настройки); у Отчёты — стрелка вниз.
    final chevrons = find.byIcon(Icons.chevron_right_rounded);
    expect(chevrons, findsNWidgets(3));
    expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsOneWidget);
    final firstChevronX = tester.getTopRight(chevrons.at(0)).dx;
    for (int i = 1; i < 3; i++) {
      expect(tester.getTopRight(chevrons.at(i)).dx, closeTo(firstChevronX, 0.5));
    }

    final panelSize = tester.getSize(find.byKey(const ValueKey('map_floating_menu_panel')));
    expect(panelSize.width, lessThanOrEqualTo(236.0));
  });

  testWidgets('подменю Отчёты раскрывается без закрытия меню и запускает подпункты', (tester) async {
    bool isOpen = true;
    bool customReportTapped = false;

    await tester.pumpWidget(
      wrapApp(
        StatefulBuilder(
          builder: (context, setState) => Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: MapFloatingMenu(
                isOpen: isOpen,
                onToggle: () => setState(() => isOpen = !isOpen),
                onClose: () => setState(() => isOpen = false),
                entries: sampleEntries(
                  onCustomReport: () => customReportTapped = true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('По инцидентам'), findsNothing);
    expect(find.text('Реестры и отчёты'), findsNothing);
    expect(find.text('Конструктор отчётов'), findsNothing);

    await tester.tap(find.text('Отчёты'));
    await tester.pumpAndSettle();

    expect(isOpen, isTrue);
    expect(find.text('По инцидентам'), findsOneWidget);
    expect(find.text('Реестры и отчёты'), findsOneWidget);
    expect(find.text('Конструктор отчётов'), findsOneWidget);

    final sub1Left = tester.getTopLeft(find.text('По инцидентам')).dx;
    final sub2Left = tester.getTopLeft(find.text('Реестры и отчёты')).dx;
    final sub3Left = tester.getTopLeft(find.text('Конструктор отчётов')).dx;
    expect(sub1Left, closeTo(sub2Left, 0.5));
    expect(sub3Left, closeTo(sub2Left, 0.5));

    await tester.tap(find.text('Конструктор отчётов'));
    await tester.pumpAndSettle();

    expect(customReportTapped, isTrue);
    expect(isOpen, isFalse);
    expect(find.byKey(const ValueKey('map_floating_menu_panel')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('map_floating_menu_button')));
    await tester.pumpAndSettle();
    expect(find.text('Конструктор отчётов'), findsNothing);
  });

  testWidgets('нажатие на кнопку меню автоматически опускает таблицу с домами вниз', (tester) async {
    final sheetController = DraggableScrollableController();
    bool isMenuOpen = false;

    await tester.pumpWidget(
      wrapApp(
        StatefulBuilder(
          builder: (context, setState) {
            void collapseSheet() {
              if (sheetController.isAttached && sheetController.size > 0.06) {
                sheetController.animateTo(
                  0.05,
                  duration: const Duration(milliseconds: 280),
                  curve: Curves.easeOutCubic,
                );
              }
            }

            return Stack(
              children: [
                DraggableScrollableSheet(
                  controller: sheetController,
                  initialChildSize: 0.5,
                  minChildSize: 0.05,
                  maxChildSize: 0.5,
                  builder: (context, scrollController) => Container(
                    color: Colors.grey.shade900,
                    child: ListView(
                      controller: scrollController,
                      children: const [Text('Список домов')],
                    ),
                  ),
                ),
                Positioned(
                  top: 12,
                  right: 12,
                  child: MapFloatingMenu(
                    isOpen: isMenuOpen,
                    onToggle: () {
                      final willOpen = !isMenuOpen;
                      setState(() => isMenuOpen = willOpen);
                      if (willOpen) collapseSheet();
                    },
                    onClose: () => setState(() => isMenuOpen = false),
                    entries: sampleEntries(),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(sheetController.size, closeTo(0.5, 0.01));

    await tester.tap(find.byKey(const ValueKey('map_floating_menu_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('map_floating_menu_panel')), findsOneWidget);
    expect(sheetController.size, closeTo(0.05, 0.01));

    sheetController.dispose();
  });

  testWidgets('нажатие на пункт закрывает меню и вызывает callback', (tester) async {
    bool isOpen = true;
    bool settingsTapped = false;

    await tester.pumpWidget(
      wrapApp(
        StatefulBuilder(
          builder: (context, setState) => Align(
            alignment: Alignment.topRight,
            child: MapFloatingMenu(
              isOpen: isOpen,
              onToggle: () => setState(() => isOpen = !isOpen),
              onClose: () => setState(() => isOpen = false),
              entries: sampleEntries(onSettings: () => settingsTapped = true),
            ),
          ),
        ),
        theme: AppTheme.lightTheme,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Настройки'));
    await tester.pumpAndSettle();

    expect(settingsTapped, isTrue);
    expect(isOpen, isFalse);
    expect(find.byKey(const ValueKey('map_floating_menu_panel')), findsNothing);
  });
}
