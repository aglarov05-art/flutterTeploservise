import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/legal_info_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/app_legal_config.dart';
import 'package:teploservice_flutter/widgets/auto_dismiss_scaffold_messenger.dart';
import 'package:teploservice_flutter/widgets/ios_ui.dart';

class _FakeUsersPresenceNotifier extends UsersNotifier {
  final UsersState initial;
  _FakeUsersPresenceNotifier(this.initial);

  @override
  UsersState build() => initial;
}

class _StaticBoolNotifier extends PersistedBoolMapNotifier {
  _StaticBoolNotifier({required super.storageKey, super.defaultValue});

  @override
  bool build() => defaultValue;

  @override
  Future<void> setValue(bool value) async {
    state = value;
  }
}

void main() {
  test('V42: AppLegalConfig.appVersion совпадает с pubspec.yaml и письмом поддержки', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*([^\s+]+)', multiLine: true).firstMatch(pubspec);
    expect(match, isNotNull);
    final pubspecVersion = match!.group(1)!;
    expect(AppLegalConfig.appVersion, pubspecVersion);

    final legalSrc = File('lib/screens/legal_info_screen.dart').readAsStringSync();
    expect(
      legalSrc,
      contains('Поддержка Pulse (\${AppLegalConfig.appVersion})'),
    );
    expect(legalSrc, contains('mailto:\${AppLegalConfig.supportEmail}?subject='));
  });

  testWidgets('V43: на экране поддержки можно открыть полный URL портала', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: LegalInfoScreen(mode: LegalInfoMode.support),
      ),
    );
    await tester.pumpAndSettle();

    final btn = find.byKey(const ValueKey('support_url_show_full_btn'));
    await tester.scrollUntilVisible(btn, 200);
    await tester.pumpAndSettle();
    await tester.tap(btn);
    await tester.pumpAndSettle();

    expect(find.text(AppLegalConfig.supportUrl), findsOneWidget);
  });

  testWidgets('S10: профиль деактивированного сотрудника вне сети не показывает «Заблокирован»',
      (tester) async {
    final deactivated = APIUserResponse(
      id: 10,
      username: 'old_emp',
      email: 'old@example.com',
      firstName: 'Иван',
      lastName: 'Петров',
      role: UserRole.operatorUser,
      isActive: false,
      isBlocked: false,
      createdAt: '2026-01-01T00:00:00Z',
    );
    final state = UsersState(users: [deactivated], isLoading: false);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          usersWithPresenceProvider.overrideWith(() => _FakeUsersPresenceNotifier(state)),
          permissionStateProvider.overrideWithBuild(
            (_, _) => const PermissionSnapshot(isLoaded: true),
          ),
        ],
        child: MaterialApp(home: UserProfileScreen(user: deactivated)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Деактивирован'), findsOneWidget);
    expect(find.text('Не в сети'), findsOneWidget);
    expect(find.text('Заблокирован'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('S09: переключатели карты меняют общие Riverpod-провайдеры', (tester) async {
    final pipes = _StaticBoolNotifier(storageKey: 'map_show_pipes', defaultValue: true);
    final container = ProviderContainer(
      overrides: [
        mapShowPipesProvider.overrideWith(() => pipes),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(mapShowPipesProvider), isTrue);
    await container.read(mapShowPipesProvider.notifier).setValue(false);
    expect(container.read(mapShowPipesProvider), isFalse);
  });

  testWidgets('S21: длинный многострочный SnackBar не обрезается 3 строками и прокручивается',
      (tester) async {
    final key = GlobalKey<ScaffoldMessengerState>();
    const longText = 'Строка 1\nСтрока 2\nСтрока 3\nСтрока 4\nСтрока 5 — финальный маркер';

    await tester.pumpWidget(
      MaterialApp(
        builder: (ctx, child) => AutoDismissScaffoldMessenger(
          key: key,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    key.currentState!.showSnackBar(
      const SnackBar(content: Text(longText), duration: Duration(seconds: 5)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    final textWidget = tester.widget<Text>(find.text(longText));
    expect(textWidget.maxLines, isNull);
    expect(find.byType(SingleChildScrollView), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('S22: IosSegmentedControl поддерживает клавиатурные стрелки и семантику selected',
      (tester) async {
    var selected = 'a';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (ctx, setState) => IosSegmentedControl<String>(
              segments: const {'a': 'Первая', 'b': 'Вторая', 'c': 'Третья'},
              selected: selected,
              onChanged: (v) => setState(() => selected = v),
            ),
          ),
        ),
      ),
    );

    final firstSemantics = tester.getSemantics(find.text('Первая'));
    expect(firstSemantics.flagsCollection.isSelected, Tristate.isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(selected, 'b');
    expect(tester.getSemantics(find.text('Вторая')).flagsCollection.isSelected, Tristate.isTrue);
    expect(tester.getSemantics(find.text('Первая')).flagsCollection.isSelected, Tristate.isFalse);
  });

  testWidgets('R03: сужение Split View сохраняет выбранную категорию и позволяет вернуться в список',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserProvider.overrideWith((_) => Completer<APIUserResponse>().future),
          permissionStateProvider.overrideWithBuild(
            (_, _) => const PermissionSnapshot(isLoaded: true, isAdmin: true),
          ),
          themeControllerProvider.overrideWithBuild((_, _) => ThemePreference.dark),
          mapShowPipesProvider.overrideWith(
            () => _StaticBoolNotifier(storageKey: 'map_show_pipes'),
          ),
          mapUnreadShakeEnabledProvider.overrideWith(
            () => _StaticBoolNotifier(storageKey: 'map_unread_shake_enabled'),
          ),
          isOfflineProvider.overrideWithValue(false),
          pendingCountsProvider.overrideWith((_) => Stream.value(const PendingCounts())),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // После прокрутки ждём переразметки левой панели перед нажатием.
    await tester.scrollUntilVisible(
      find.text('Оформление и карта'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Оформление и карта').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Оформление и карта'));
    await tester.pumpAndSettle();
    expect(find.text('Тема приложения'), findsOneWidget);

    // Сужаем окно ниже 860 px — остаёмся в «Оформление и карта»
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(find.text('Тема приложения'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings_narrow_back_to_list')), findsOneWidget);

    // Возврат к списку категорий
    await tester.tap(find.byKey(const ValueKey('settings_narrow_back_to_list')));
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
