import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/app_update_provider.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/accountant_help_screen.dart';
import 'package:teploservice_flutter/screens/cashier_help_screen.dart';
import 'package:teploservice_flutter/screens/gis_screen.dart';
import 'package:teploservice_flutter/screens/receipt_generation_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';

const _phone = Size(320, 568);
const _entry = 'Инструкция бухгалтера (начисления, ПУ, нормативы и ГИС)';
const _quickStart = 'Быстрый старт за 15 минут';
const _print = 'Печать квитанций 1/2/4/6/8 на А4, расшифровки и QR';
const _gis = 'Выгрузка ПД и квитирование в ГИС ЖКХ для УК/ТСЖ и РСО/РЦ';
const _helpKey = ValueKey('accountant_help_button');

class _UnusedStore extends Fake implements OfflineCacheStore {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf')))
        .load();
  });

  final requests = <String>[];
  Future<void> start(WidgetTester t, Widget page, {Size size = _phone}) async {
    requests.clear();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request.path);
            final data = switch (request.path) {
              '/receipts/batch-data' => {
                'items': [
                  {'account_number': '123'},
                ],
              },
              _ => [],
            };
            handler.resolve(
              Response(requestOptions: request, data: data, statusCode: 200),
            );
          },
        ),
      );
    addTearDown(dio.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          isOfflineProvider.overrideWithValue(true),
          dioProvider.overrideWithValue(dio),
          gisTemplatesProvider.overrideWith((_) async => []),
          offlineCacheStoreProvider.overrideWithValue(_UnusedStore()),
          permissionStateProvider.overrideWithBuild(
            (_, _) => const PermissionSnapshot(
              isLoaded: true,
              permissions: {PermissionKey.incidentRead: true},
            ),
          ),
          currentUserProvider.overrideWith(
            (_) async => APIUserResponse(
              id: 1,
              username: 'office',
              email: 'office@example.test',
              firstName: 'Анна',
              lastName: 'Иванова',
              role: UserRole.officeWorker,
              isActive: true,
              createdAt: '2026-01-01T00:00:00Z',
            ),
          ),
          appUpdateVersionProvider.overrideWithValue(null),
          installerDownloadsProvider.overrideWith(
            (_) async => const InstallerDownloads(windows: null, android: null),
          ),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          pendingCountsProvider.overrideWith(
            (_) => Stream.value(const PendingCounts()),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          supportedLocales: const [Locale('ru')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          // Дополнительный маршрут сохраняет реальную кнопку «Назад» в AppBar.
          initialRoute: '/work',
          routes: {'/': (_) => const SizedBox.shrink(), '/work': (_) => page},
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> checkHelp(
    WidgetTester t,
    String heading, {
    Finder? entry,
  }) async {
    requests.clear();
    if (entry == null) {
      final title = find.descendant(
        of: find.byType(AppBar),
        matching: find.text(heading == _print ? 'Квитанции' : 'ГИС ЖКХ'),
      );
      expect(t.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
      expect(
        find.byTooltip('Инструкция бухгалтера').hitTestable(),
        findsOneWidget,
      );
      expect(
        find
            .descendant(of: find.byType(AppBar), matching: find.byKey(_helpKey))
            .hitTestable(),
        findsOneWidget,
      );
    }
    await tap(t, entry ?? find.byKey(_helpKey));
    expect(find.byType(AccountantHelpScreen), findsOneWidget);
    expect(find.text(heading).hitTestable(), findsWidgets);
    expect(
      requests,
      isEmpty,
      reason: 'При чтении инструкции не должно быть запросов к API',
    );
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(AccountantHelpScreen), findsNothing);
    expect(t.takeException(), isNull);
  }

  testWidgets('Настройки → Биллинг и начисления → обе инструкции без сети', (
    t,
  ) async {
    await start(t, const SettingsScreen());
    await tap(t, find.text('Биллинг и начисления'));
    await t.scrollUntilVisible(
      find.text(_entry),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    expect(find.text('ИНСТРУКЦИИ'), findsOneWidget);
    await tap(t, find.text('Инструкция кассира'));
    expect(find.byType(CashierHelpScreen), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await checkHelp(t, _quickStart, entry: find.text(_entry));
  });

  testWidgets(
    'Поиск настроек на компьютере находит офлайн-инструкцию бухгалтера',
    (t) async {
      await start(t, const SettingsScreen(), size: const Size(1200, 800));
      await t.enterText(find.byType(TextField), 'инструкция бухгалтера');
      await t.pumpAndSettle();
      expect(find.text('Биллинг и начисления › Инструкции'), findsOneWidget);
      await checkHelp(
        t,
        _quickStart,
        entry: find.text(_entry, findRichText: true).hitTestable().first,
      );
    },
  );

  testWidgets(
    'Квитанции на 320 px открывают раздел о печати, сохраняют предпросмотр',
    (t) async {
      await start(t, const ReceiptGenerationScreen());
      await tap(t, find.text('По Л/С'));
      await t.enterText(find.byKey(const Key('receipts_account_field')), '123');
      await tap(t, find.text('Показать'));
      final preview = find.byKey(const Key('receipts_mobile_preview_btn'));
      expect(preview.hitTestable(), findsOneWidget);
      await checkHelp(t, _print);
      expect(preview.hitTestable(), findsOneWidget);
      expect(find.text('123'), findsOneWidget);
      t.view.physicalSize = const Size(1200, 800);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('receipts_split_view')), findsOneWidget);
      await checkHelp(t, _print);
    },
  );

  testWidgets('ГИС открывает справку из ПД и квитирования при ширине 320 px', (
    t,
  ) async {
    await start(t, const GisScreen());
    expect(find.byKey(_helpKey), findsNothing);
    for (final section in ['2. Начисления (ПД)', '3. Оплаты и квитирование']) {
      await tap(t, find.byTooltip('Выбрать раздел ГИС ЖКХ'));
      await tap(t, find.text(section));
      expect(find.byTooltip('Обновить'), findsOneWidget);
      expect(find.byTooltip('Исполнители ГИС ЖКХ'), findsOneWidget);
      await checkHelp(t, _gis);
    }
    t.view.physicalSize = const Size(1366, 768);
    await t.pumpAndSettle();
    await tap(t, find.byKey(const Key('gis_tab_billingPd')));
    await checkHelp(t, _gis);
    await tap(t, find.byKey(const Key('gis_tab_meters')));
    expect(find.byKey(_helpKey), findsNothing);
  });
}
