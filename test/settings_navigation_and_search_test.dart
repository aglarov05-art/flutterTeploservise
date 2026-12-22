import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/app_update_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/settings/settings_catalog.dart';
import 'package:teploservice_flutter/screens/settings/settings_ios_widgets.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/installer_downloads.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/utils/app_theme.dart';
import 'package:teploservice_flutter/utils/app_legal_config.dart';
import 'package:teploservice_flutter/widgets/web_update_panel.dart';

class _FixedPermissionNotifier extends PermissionStateNotifier {
  final PermissionSnapshot _snapshot;
  _FixedPermissionNotifier(this._snapshot);

  @override
  PermissionSnapshot build() => _snapshot;
}

class _FixedThemeController extends ThemeController {
  @override
  ThemePreference build() => ThemePreference.dark;

  @override
  Future<void> setTheme(ThemePreference pref) async {
    state = pref;
  }
}

APIUserResponse _makeTestUser({UserRole role = UserRole.admin}) {
  return APIUserResponse(
    id: 1,
    username: 'shamil_admin',
    email: 'admin@teplo.ru',
    lastName: 'Агларов',
    firstName: 'Шамиль',
    role: role,
    isActive: true,
    createdAt: '2026-01-01T00:00:00Z',
  );
}

PermissionSnapshot _allPermsSnapshot() {
  return const PermissionSnapshot(
    isLoaded: true,
    isAdmin: true,
    permissions: {
      PermissionKey.accountCreate: true,
      PermissionKey.accountUpdate: true,
      PermissionKey.reportRead: true,
      PermissionKey.dataExport: true,
      PermissionKey.dataImport: true,
      PermissionKey.userRead: true,
      PermissionKey.residentRead: true,
      PermissionKey.savedLocationRead: true,
      PermissionKey.managementCompanyRead: true,
    },
  );
}

void main() {
  group('searchSettingsCatalog', () {
    final sampleCategories = [
      const SettingsCategory(
        id: 'billing',
        title: 'Биллинг и начисления',
        shortSummary: 'Тарифы, начисления, квитанции',
        introDescription: 'Описание биллинга',
        icon: Icons.calculate_rounded,
        color: Colors.orange,
        groupIndex: 0,
        subgroups: [
          SettingsSubgroup(
            title: 'Тарифы и услуги',
            entries: [
              SettingsEntry(
                id: 'tariffs',
                title: 'Тарифы',
                subtitle: 'Отопление, ГВС, ТБО',
                icon: Icons.price_change,
                iconColor: Colors.deepOrange,
                keywords: ['ставки', 'цены', 'отопление'],
              ),
            ],
          ),
        ],
      ),
      const SettingsCategory(
        id: 'docs',
        title: 'Документы и оплаты',
        shortSummary: 'Платёжки, XLS, аудит',
        introDescription: 'Описание документов',
        icon: Icons.receipt_long,
        color: Colors.indigo,
        groupIndex: 0,
        subgroups: [
          SettingsSubgroup(
            title: 'Загрузка из таблиц',
            entries: [
              SettingsEntry(
                id: 'import_xls',
                title: 'Импорт XLS',
                subtitle: 'Загрузка из Excel',
                icon: Icons.upload_file,
                iconColor: Colors.teal,
                keywords: ['excel', 'эксель', 'таблица'],
              ),
            ],
          ),
        ],
      ),
      const SettingsCategory(
        id: 'subs',
        title: 'Абоненты и льготы',
        shortSummary: 'Льготы, счётчики',
        introDescription: 'Описание абонентов',
        icon: Icons.card_giftcard,
        color: Colors.green,
        groupIndex: 0,
        subgroups: [
          SettingsSubgroup(
            title: 'Показания',
            entries: [
              SettingsEntry(
                id: 'meters',
                title: 'Показания счётчиков',
                subtitle: 'Ввод показаний воды и газа',
                icon: Icons.speed,
                iconColor: Colors.orange,
                keywords: ['ипу', 'вода', 'газ'],
              ),
            ],
          ),
        ],
      ),
    ];

    test('находит с нормализацией ё ↔ е и по синонимам', () {
      final meterHits = searchSettingsCatalog(sampleCategories, 'счетчики');
      expect(meterHits, isNotEmpty);
      expect(meterHits.first.entry.id, 'meters');

      final xlsHits = searchSettingsCatalog(sampleCategories, 'Эксель');
      expect(xlsHits, isNotEmpty);
      expect(xlsHits.first.entry.id, 'import_xls');
      expect(xlsHits.first.breadcrumb, 'Документы и оплаты › Загрузка из таблиц');
    });

    test('учитывает только переданные категории (права доступа)', () {
      final limited = [sampleCategories.first];
      expect(searchSettingsCatalog(limited, 'эксель'), isEmpty);
      expect(availableQuickSearches(limited), contains('Тарифы'));
      expect(availableQuickSearches(limited), isNot(contains('Импорт XLS')));
    });
  });

  test('Поиск загрузок по установке, платформе и расширению файла', () {
    final catalog = [settingsDownloadsCategory(onWindows: () {}, onAndroid: () {})];
    List<String> ids(String query) => searchSettingsCatalog(catalog, query)
        .map((match) => match.entry.id).toList();
    for (final query in ['установить', 'Установка', 'установить приложение', 'скачать']) {
      expect(ids(query), unorderedEquals(['download_windows_app', 'download_android_app']));
    }
    expect(ids('EXE'), ['download_windows_app']);
    expect(ids('APK'), ['download_android_app']);
    expect(ids('установить windows'), ['download_windows_app']);
    expect(ids('установка андроид'), ['download_android_app']);
  });

  group('SettingsScreen iOS UX', () {
    Widget buildSettingsApp({
      PermissionSnapshot? perms,
      PendingCounts counts = const PendingCounts(),
      String? standaloneCategoryId,
      Future<InstallerDownloads> Function()? downloads,
      String webVersion = AppLegalConfig.appVersion,
      Future<bool> Function(Uri)? openWebUpdate,
    }) {
      return ProviderScope(
        overrides: [
          currentUserProvider.overrideWith((_) async => _makeTestUser()),
          permissionStateProvider.overrideWith(
            () => _FixedPermissionNotifier(perms ?? _allPermsSnapshot()),
          ),
          outboxActiveItemsProvider.overrideWith((_) => Stream.value(const [])),
          pendingCountsProvider.overrideWith((ref) => Stream.value(counts)),
          themeControllerProvider.overrideWith(_FixedThemeController.new),
          installerSupportedProvider.overrideWith((_) async => true),
          webVersionProvider.overrideWith((_) async => webVersion),
          if (openWebUpdate != null)
            openWebUpdateProvider.overrideWithValue(openWebUpdate),
          installerDownloadsProvider.overrideWith((_) async =>
              downloads == null ? const InstallerDownloads(windows: null, android: null) : await downloads()),
        ],
        child: Consumer(
          builder: (_, ref, _) => MaterialApp(
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: ref.watch(themeModeProvider),
            home: SettingsScreen(standaloneCategoryId: standaloneCategoryId),
          ),
        ),
      );
    }

    if (!kIsWeb) {
      testWidgets(
        'В начале настроек видны новая версия, красный индикатор и переход к установке',
        (tester) async {
          final desktop = defaultTargetPlatform == TargetPlatform.windows;
          tester.view.physicalSize = desktop ? const Size(1140, 760) : const Size(320, 740);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final artifact = (size: 1024, sha256: 'a' * 64);
          await tester.pumpWidget(buildSettingsApp(
            downloads: () async => InstallerDownloads(
              windows: '1999.0.0',
              android: '1998.3.4',
              windowsArtifact: artifact,
              androidArtifact: artifact,
            ),
          ));
          await tester.pumpAndSettle();
          final version = desktop ? '1999.0.0' : '1998.3.4';
          final title = find.text('Доступно обновление $version');
          expect(title.hitTestable(), findsOneWidget);
          final tile = tester.widget<SettingsNavTile>(find.ancestor(
            of: title, matching: find.byType(SettingsNavTile),
          ));
          expect(tile.badgeCount, 1);
          expect(tile.badgeIsError, isTrue);
          expect(tile.trailingText, isNull);
          await tester.tap(title);
          await tester.pumpAndSettle();
          expect(find.text('Обновить сейчас'), findsOneWidget);
          expect(find.textContaining('Доступна версия $version'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant(<TargetPlatform>{
          TargetPlatform.android, TargetPlatform.windows,
        }),
      );
    }

    if (kIsWeb) {
      testWidgets('Переход к обновлению сайта только после подтверждения', (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final opened = <Uri>[];
        await tester.pumpWidget(buildSettingsApp(
          webVersion: '1999.0.0',
          openWebUpdate: (uri) async {
            opened.add(uri);
            return true;
          },
        ));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Доступно обновление 1999.0.0'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Обновить сейчас'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Сохраните изменения'), findsOneWidget);
        await tester.tap(find.text('Отмена'));
        await tester.pumpAndSettle();
        expect(opened, isEmpty);
        await tester.tap(find.text('Обновить сейчас'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Продолжить'));
        await tester.pumpAndSettle();
        expect(opened, [Uri.base.resolve('/update.html')]);
        expect(tester.takeException(), isNull);
      });

      testWidgets('Загрузки показывают версии и повторяют запрос при ошибке', (tester) async {
        var attempts = 0;
        await tester.pumpWidget(buildSettingsApp(
          standaloneCategoryId: 'downloads',
          downloads: () async {
            if (attempts++ == 0) throw const FormatException();
            return const InstallerDownloads(windows: '5.1.3', android: null);
          },
        ));
        await tester.pumpAndSettle();
        SettingsNavTile row(String os) => tester.widget<SettingsNavTile>(
          find.widgetWithText(SettingsNavTile, 'Скачать для $os'),
        );
        expect(row('Windows').subtitle, 'Версия неизвестна · .exe');
        expect(row('Windows').onTap, isNotNull);
        await tester.tap(find.text('Проверить версии ещё раз'));
        await tester.pumpAndSettle();
        expect(attempts, 2);
        expect(row('Windows').subtitle, 'Версия 5.1.3 · .exe');
        expect(row('Windows').onTap, isNotNull);
        expect(row('Android').subtitle, 'Пока недоступно · .apk');
        expect(row('Android').onTap, isNull);
        expect(find.text('Проверить версии ещё раз'), findsNothing);
      });
    }

    testWidgets('S22 — стрелки перемещают выбор и фокус, включая край списка карт', (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(buildSettingsApp(standaloneCategoryId: 'appearance'));
      await tester.pumpAndSettle();
      Future<void> checkChoice(String label) async {
        await tester.pumpAndSettle();
        final item = find.bySemanticsLabel(label);
        final data = tester.getSemantics(item).flagsCollection;
        expect(data.isSelected, Tristate.isTrue, reason: label);
        expect(data.isFocused, Tristate.isTrue, reason: label);
        expect(item.hitTestable(), findsOneWidget);
      }

      await tester.tap(find.text('Тёмная'));
      await checkChoice('Тема: Тёмная');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await checkChoice('Тема: Светлая');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await checkChoice('Тема: Тёмная');
      await tester.ensureVisible(find.text('OpenStreetMap'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenStreetMap'));
      await checkChoice('Подложка карты: OpenStreetMap');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await checkChoice('Подложка карты: Улицы Esri');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await checkChoice('Подложка карты: OpenStreetMap');
    });

    testWidgets('На высоте 300 можно дойти до сброса поиска', (tester) async {
      tester.view.physicalSize = const Size(568, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(buildSettingsApp());
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'несуществующееслово');
      await tester.pumpAndSettle();
      final reset = find.text('Сбросить поиск');
      await tester.ensureVisible(reset);
      await tester.pumpAndSettle();
      expect(reset.hitTestable(), findsOneWidget);
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(find.text('Ничего не найдено'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('главный экран показывает профиль, поиск и категории вместо простыни',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp());
      await tester.pumpAndSettle();

      expect(find.text('Настройки'), findsOneWidget);
      expect(find.text('Агларов Шамиль'), findsOneWidget);
      expect(find.byType(SettingsSearchBar), findsOneWidget);

      // На главном экране видны категории, а не все 32 вложенных пункта сразу.
      expect(find.text('Биллинг и начисления'), findsOneWidget);
      expect(find.text('Документы и оплаты'), findsOneWidget);
      expect(find.text('Абоненты и льготы'), findsOneWidget);
      expect(find.text('Отчёты и аналитика'), findsOneWidget);
      expect(find.text('Реквизиты организаций'), findsNothing);
    });

    testWidgets('переход в категорию показывает вводную карточку и подкатегории',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Биллинг и начисления'));
      await tester.pumpAndSettle();

      expect(find.text('ТАРИФЫ И УСЛУГИ'), findsOneWidget);
      expect(find.text('РАСЧЁТ И ПЕЧАТЬ'), findsOneWidget);
      expect(find.text('Тарифы'), findsOneWidget);
      expect(find.text('Дополнительные услуги'), findsOneWidget);
      expect(find.text('Квитанции'), findsOneWidget);
    });

    testWidgets('поиск общих настроек ИИ для диалогов WhatsApp и инцидентов на 320 px',
        (tester) async {
      tester.view.physicalSize = const Size(320, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp());
      await tester.pumpAndSettle();
      for (final query in ['Pulse AI', 'WhatsApp', 'ватсап', 'вацап', 'ответы', 'инциденты']) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(find.text('Ответы с ИИ', findRichText: true), findsWidgets, reason: query);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('живой поиск находит по синонимам и показывает путь категории',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp());
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'эксель');
      await tester.pumpAndSettle();

      expect(find.text('Документы и оплаты › Загрузка из таблиц'), findsOneWidget);

      // Несуществующий запрос → дружелюбный empty-state + кнопка сброса.
      await tester.enterText(find.byType(TextField), 'абракадабра123');
      await tester.pumpAndSettle();

      expect(find.text('Ничего не найдено'), findsOneWidget);
      await tester.tap(find.text('Сбросить поиск'));
      await tester.pumpAndSettle();

      expect(find.text('Биллинг и начисления'), findsOneWidget);
    });

    testWidgets('баннер синхронизации появляется при наличии неотправленных изменений',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp(
        counts: const PendingCounts(pending: 3, failed: 1),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Есть ошибки синхронизации'), findsOneWidget);
    });

    testWidgets('на широком экране включается двухколоночный Split View',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp());
      await tester.pumpAndSettle();

      // Слева категории, справа сразу содержимое активной категории (Биллинг).
      expect(find.text('ТАРИФЫ И УСЛУГИ'), findsOneWidget);
      expect(find.text('Тарифы'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'абракадабра123');
      await tester.pumpAndSettle();
      expect(find.text('Ничего не найдено'), findsOneWidget);
      expect(
        find.text('Ранее открытый раздел (не относится к поиску) · Биллинг и начисления'),
        findsOneWidget,
      );
      await tester.tap(find.text('Сбросить поиск'));
      await tester.pumpAndSettle();

      // Клик по «Оформление и карта» переключает правую панель.
      await tester.scrollUntilVisible(
        find.text('Оформление и карта'),
        200,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.tap(find.text('Оформление и карта'));
      await tester.pumpAndSettle();

      expect(find.text('ВНЕШНИЙ ВИД'), findsOneWidget);
      expect(find.text('Тема приложения'), findsOneWidget);
      expect(find.text('Показать трубы'), findsOneWidget);
    });

    testWidgets('standaloneCategoryId=documents открывает категорию Документы и оплаты целиком',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp(standaloneCategoryId: 'documents'));
      await tester.pumpAndSettle();

      expect(find.text('Документы и оплаты'), findsWidgets);
      expect(find.text('Платёжные документы'), findsOneWidget);
      expect(find.text('Монитор активности'), findsOneWidget);
      expect(find.text('Аудит операций'), findsOneWidget);
      expect(find.text('Импорт начислений XLS'), findsOneWidget);
      // Других категорий на этом экране нет.
      expect(find.text('Биллинг и начисления'), findsNothing);
    });

    for (final denied in [null, PermissionKey.dataExport, PermissionKey.savedLocationRead]) {
      testWidgets('Выгрузка домов в настройках и поиске, отозвано — $denied', (tester) async {
        final admin = _allPermsSnapshot();
        final rights = admin.copyWith(
          permissions: {...admin.permissions}..remove(denied),
        );
        await tester.pumpWidget(buildSettingsApp(perms: rights));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'выгрузка домов');
        await tester.pumpAndSettle();
        expect(
          find.text('Выгрузка домов в Excel', findRichText: true),
          denied == null ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('право экспорта без чтения отчётов не открывает их в меню и поиске',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final admin = _allPermsSnapshot();
      final limited = admin.copyWith(
        permissions: {...admin.permissions}..remove(PermissionKey.reportRead),
      );
      await tester.pumpWidget(buildSettingsApp(perms: limited));
      await tester.pumpAndSettle();
      expect(find.text('Документы и оплаты'), findsOneWidget);
      expect(find.text('Отчёты и аналитика'), findsNothing);

      await tester.enterText(find.byType(TextField), 'оборотная');
      await tester.pumpAndSettle();
      expect(find.text('Оборотная ведомость', findRichText: true), findsNothing);
      expect(find.text('Ничего не найдено'), findsOneWidget);
    });

    testWidgets('поиск в настройках находит все 9 отчётов и реестров по названию, но не дублирует их в категории',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSettingsApp());
      await tester.pumpAndSettle();

      const expectedReports = <(String query, String title, String breadcrumb)>[
        ('оборотная', 'Оборотная ведомость', 'Отчёты и аналитика › Реестры и отчёты'),
        ('неплательщиков', 'Список неплательщиков', 'Отчёты и аналитика › Реестры и отчёты'),
        ('сводка по дом', 'Сводка по домам', 'Отчёты и аналитика › Реестры и отчёты'),
        ('помесячная', 'Помесячная динамика', 'Отчёты и аналитика › Реестры и отчёты'),
        ('старение долгов', 'Старение долгов и дисциплина', 'Отчёты и аналитика › Реестры и отчёты'),
        ('реестр оплат', 'Реестр оплат', 'Отчёты и аналитика › Реестры и отчёты'),
        ('реестр квитанций', 'Реестр квитанций', 'Отчёты и аналитика › Реестры и отчёты'),
        ('статистика льгот', 'Статистика льгот', 'Отчёты и аналитика › Реестры и отчёты'),
        ('экспорт в excel', 'Экспорт в Excel', 'Отчёты и аналитика › Реестры и отчёты'),
      ];

      for (final (query, title, breadcrumb) in expectedReports) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(
          find.text(title, findRichText: true),
          findsWidgets,
          reason: 'Не найден отчёт по запросу "$query"',
        );
        expect(
          find.text(breadcrumb),
          findsWidgets,
          reason: 'Неверная крошка для "$query"',
        );
      }

      // Сбрасываем поиск и открываем категорию «Отчёты и аналитика»: searchOnly пункты не дублируются
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Отчёты и аналитика'));
      await tester.pumpAndSettle();
      expect(find.text('Реестры и отчёты'), findsOneWidget);
      expect(find.text('Конструктор отчётов'), findsOneWidget);
      expect(find.text('Реестр оплат'), findsNothing);
      expect(find.text('Старение долгов и дисциплина'), findsNothing);
    });
  });
}
