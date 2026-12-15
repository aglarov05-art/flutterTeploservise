import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/import_center/import_center_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

import 'offline/fake_adapter.dart';

class _Permissions extends PermissionStateNotifier {
  final Set<String> granted;
  _Permissions(this.granted);

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {for (final permission in granted) permission: true},
  );
}

class _Theme extends ThemeController {
  @override
  ThemePreference build() => ThemePreference.light;
}

const _houses = 'Загрузка МКД и счетов';
const _billing = 'Импорт начислений XLS';
const _legacy = 'Перенос из старой системы';
const _routes = {
  _houses: ('Центр импорта данных', 'Этап 1 из 5 · МКД', 0),
  _billing: (_billing, 'Этап 4 из 5 · Начисления XLS', 3),
  _legacy: (_legacy, 'Этап 5 из 5 · Миграция БД', 4),
};

void main() {
  const permissions = <String, (Set<String>, Set<String>)>{
    'только чтение': ({PermissionKey.accountRead}, {}),
    'только экспорт': ({PermissionKey.dataExport}, {}),
    'создание счетов': ({PermissionKey.accountCreate}, {_houses}),
    'импорт счетов': ({PermissionKey.accountImport}, {_houses, _billing}),
    'импорт данных': ({PermissionKey.dataImport}, {_houses, _billing, _legacy}),
    'импорт и дополнительные инструменты': (
      {
        PermissionKey.accountCreate,
        PermissionKey.accountImport,
        PermissionKey.dataImport,
        PermissionKey.meterGisExchange,
        PermissionKey.receiptReconcileRead,
      },
      {_houses, _billing, _legacy},
    ),
  };
  for (final entry in permissions.entries) {
    final (granted, visible) = entry.value;
    for (final size in [const Size(320, 568), const Size(390, 844)]) {
      testWidgets('Импорт в настройках, ${entry.key}, $size', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final api = FakeAdapter()
          ..on('GET', '/api/v1/boiler-houses/', (_) => const FakeReply(200, []))
          ..on(
            'GET',
            '/api/v1/import/status-overview',
            (_) => const FakeReply(200, {
              'houses_total': 12,
              'accounts_total': 45,
            }),
          )
          ..on(
            'GET',
            '/api/v1/import/policy-schema',
            (_) => const FakeReply(200, {'catalog': {}, 'presets': []}),
          );
        final dio = fakeDio(api);
        addTearDown(dio.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              dioProvider.overrideWithValue(dio),
              currentUserProvider.overrideWith(
                (_) async => APIUserResponse(
                  id: 1,
                  username: 'demo',
                  email: 'demo@example.invalid',
                  lastName: 'Тестовый',
                  firstName: 'Оператор',
                  role: UserRole.operatorUser,
                  isActive: true,
                  createdAt: '2026-12-01T10:00:00Z',
                ),
              ),
              permissionStateProvider.overrideWith(() => _Permissions(granted)),
              outboxActiveItemsProvider.overrideWith(
                (_) => Stream.value(const []),
              ),
              pendingCountsProvider.overrideWith(
                (_) => Stream.value(const PendingCounts()),
              ),
              themeControllerProvider.overrideWith(_Theme.new),
              isOfflineProvider.overrideWithValue(false),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: const SettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'импорт');
        await tester.pumpAndSettle();
        for (final name in _routes.keys) {
          final tile = find.text(name, findRichText: true);
          expect(tile, visible.contains(name) ? findsOneWidget : findsNothing);
          if (!visible.contains(name)) continue;
          await tester.ensureVisible(tile);
          await tester.pumpAndSettle();
          expect(tile.hitTestable(), findsOneWidget);
          await tester.tap(tile);
          if (kIsWeb) {
            // Отдаём управление браузеру для завершения обработки ответов Dio.
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
          await tester.pumpAndSettle();
          final (title, stage, index) = _routes[name]!;
          expect(find.byType(ImportCenterScreen), findsOneWidget);
          for (final text in [title, stage]) {
            final label = find.descendant(
              of: find.byType(AppBar),
              matching: find.text(text),
            );
            expect(label.hitTestable(), findsOneWidget);
            final paragraph = tester.renderObject<RenderParagraph>(label);
            expect(paragraph.didExceedMaxLines, isFalse, reason: text);
            final bounds = tester.getRect(label);
            final bar = tester.getRect(find.byType(AppBar));
            expect(bounds.top, greaterThanOrEqualTo(bar.top));
            expect(bounds.bottom, lessThanOrEqualTo(bar.bottom));
          }
          for (var i = 0; i < 5; i++) {
            final chip = find.byKey(ValueKey('import_step_$i'));
            expect(tester.widget<ChoiceChip>(chip).selected, i == index);
          }
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(api.requests.where((r) => r.method != 'GET'), isEmpty);
      });
    }
  }
}
