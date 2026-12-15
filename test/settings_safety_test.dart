import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/screens/announcements_management_screen.dart';
import 'package:teploservice_flutter/screens/residents_management_screen.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/theme_provider.dart';
import 'package:teploservice_flutter/repositories/offline_outbox_repository.dart';
import 'package:teploservice_flutter/screens/permission_editor_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/screens/sync_queue_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/outbox_sync_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

import 'offline/fake_adapter.dart';

void main() {
  group('Очередь синхронизации', () {
    late AppDatabase db;
    late OfflineOutboxRepository repo;
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      repo = OfflineOutboxRepository(db);
    });
    tearDown(() => db.close());

    Future<OfflineOutboxDb> add({bool chat = false}) => repo.enqueue(
      organizationId: 7,
      userId: 42,
      operationType: chat
          ? OutboxOperationType.incidentChatMessage
          : OutboxOperationType.cashierPayment,
      title: chat ? 'Ответ диспетчеру' : 'Оплата тепла',
      amount: chat ? null : 250.5,
      endpoint: '/example',
      payload: const {},
    );

    Widget app({
      Widget home = const SyncQueueScreen(),
      Stream<List<OfflineOutboxDb>>? outbox,
      Stream<PendingCounts>? changes,
    }) => ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        currentUserProvider.overrideWith(
          (_) => Completer<APIUserResponse>().future,
        ),
        permissionStateProvider.overrideWithBuild(
          (_, _) => const PermissionSnapshot(isLoaded: true),
        ),
        themeControllerProvider.overrideWithBuild(
          (_, _) => ThemePreference.dark,
        ),
        outboxActorScopeProvider.overrideWithValue(
          const OutboxActorScope(organizationId: 7, userId: 42),
        ),
        isOfflineProvider.overrideWithValue(false),
        canReadOfflineProvider.overrideWithValue(false),
        pendingCountsProvider.overrideWith(
          (_) => changes ?? Stream.value(const PendingCounts()),
        ),
        if (outbox != null)
          outboxActiveItemsProvider.overrideWith((_) => outbox),
        syncActivityProvider.overrideWith((_) => const Stream.empty()),
        outboxSyncActivityProvider.overrideWith((_) => const Stream.empty()),
      ],
      child: MaterialApp(home: home),
    );

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(Duration.zero);
    }

    testWidgets(
      'Платёж удаляется только после сверки, отмена сохраняет запись',
      (tester) async {
        final row = await add();
        await tester.pumpWidget(app());
        await tester.pumpAndSettle();
        final trash = find.byTooltip('Удалить из очереди');
        final confirm = find.byKey(const Key('confirm_delete_outbox_item_btn'));
        await tester.tap(trash);
        await tester.pumpAndSettle();
        expect(find.text('Оплата тепла'), findsWidgets);
        expect(find.text('Сумма: 250,50 ₽'), findsOneWidget);
        expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
        await tester.tap(find.text('Отмена'));
        await tester.pumpAndSettle();
        expect(await repo.getById(row.id), isNotNull);
        await tester.tap(trash);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(Checkbox));
        await tester.pumpAndSettle();
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(await repo.getById(row.id), isNull);
        expect(find.text('Все изменения отправлены'), findsOneWidget);
        await close(tester);
      },
    );

    testWidgets(
      'Отправка началась при открытом диалоге, сообщение остаётся в очереди',
      (tester) async {
        final row = await add(chat: true);
        await tester.pumpWidget(app());
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Удалить из очереди'));
        await tester.pumpAndSettle();
        expect(find.text('Удалить сообщение из очереди?'), findsOneWidget);
        expect(find.byType(Checkbox), findsNothing);
        await repo.markSyncing(row.id);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Удалить'));
        await tester.pumpAndSettle();
        expect((await repo.getById(row.id))?.status, OutboxStatus.syncing);
        expect(find.textContaining('Запись не удалена'), findsOneWidget);
        expect(
          find.byTooltip('Нельзя удалить во время отправки'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.delete_outline_rounded),
              )
              .onPressed,
          isNull,
        );
        await close(tester);
      },
    );

    testWidgets(
      'Настройки и очередь согласованы при задержке, ошибке и поступлении операций',
      (tester) async {
        final payment = await add();
        final chat = await add(chat: true);
        final outbox = StreamController<List<OfflineOutboxDb>>();
        final changes = StreamController<PendingCounts>();
        addTearDown(outbox.close);
        addTearDown(changes.close);
        await tester.pumpWidget(
          app(
            home: const SettingsScreen(standaloneCategoryId: 'sync_network'),
            outbox: outbox.stream,
            changes: changes.stream,
          ),
        );
        changes.add(const PendingCounts());
        await tester.pumpAndSettle();
        expect(find.text('Проверяем очередь…'), findsOneWidget);
        expect(find.textContaining('Всё отправлено'), findsNothing);
        outbox.add([payment]);
        await tester.pumpAndSettle();
        expect(find.text('Не отправлено: 1 изменение'), findsOneWidget);
        await tester.tap(find.text('Очередь синхронизации'));
        await tester.pumpAndSettle();
        expect(find.text('В очереди: 1 изменение'), findsOneWidget);
        outbox.add([
          payment,
          chat.copyWith(status: OutboxStatus.failedNeedsReview),
        ]);
        changes.add(const PendingCounts(conflict: 1, pending: 2));
        await tester.pumpAndSettle();
        expect(find.text('Не отправлено: 5 · ошибок: 2'), findsOneWidget);
        outbox.addError(StateError('Ошибка чтения'));
        await tester.pump();
        await tester.pump();
        expect(find.text('Не удалось проверить очередь'), findsOneWidget);
        expect(find.text('Все изменения отправлены'), findsNothing);
        await close(tester);
      },
    );
  });

  testWidgets(
    'При смене функции видны затронутые дома. Отмена не записывает режим',
    (tester) async {
      final server = FakeAdapter()
        ..on(
          'GET',
          '/api/v1/organizations/current',
          (_) => const FakeReply(200, {
            'id': 12,
            'name': 'Маяк',
            'organization_function': 'both',
          }),
        )
        ..on(
          'GET',
          '/api/v1/locations/',
          (_) => const FakeReply(200, [
            {
              'id': 1,
              'name': 'Дом без котельной',
              'latitude': 1,
              'longitude': 1,
              'created_at': '2026-01-01',
            },
            {
              'id': 2,
              'name': 'Дом с котельной',
              'latitude': 1,
              'longitude': 1,
              'created_at': '2026-01-01',
              'boiler_house_id': 3,
            },
            {
              'id': 3,
              'name': 'Возвращён вручную',
              'latitude': 1,
              'longitude': 1,
              'created_at': '2026-01-01',
              'off_balance_manual': true,
            },
          ]),
        );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dioProvider.overrideWithValue(fakeDio(server)),
            currentUserProvider.overrideWith(
              (_) => Completer<APIUserResponse>().future,
            ),
            permissionStateProvider.overrideWithBuild(
              (_, _) => const PermissionSnapshot(
                isLoaded: true,
                isAdmin: true,
                permissions: {PermissionKey.userRead: true},
              ),
            ),
            themeControllerProvider.overrideWithBuild(
              (_, _) => ThemePreference.dark,
            ),
            pendingCountsProvider.overrideWith(
              (_) => Stream.value(const PendingCounts()),
            ),
            outboxActiveItemsProvider.overrideWith(
              (_) => Stream.value(const []),
            ),
          ],
          child: const MaterialApp(
            home: SettingsScreen(standaloneCategoryId: 'people_orgs'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // V34: сотрудники идут первыми, «Функция организации» вынесена ниже в отдельный экран.
      expect(find.text('Управление пользователями'), findsOneWidget);
      final navTile = find.text('Функция организации');
      await tester.scrollUntilVisible(navTile, 160);
      await tester.pumpAndSettle();
      await tester.tap(navTile);
      await tester.pumpAndSettle();
      // Предупреждение отображается ДО переключателя режимов.
      expect(find.byKey(const ValueKey('org_function_warning_banner')), findsOneWidget);
      final option = find.byKey(const ValueKey('org_function_option_rso'));
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('org_function_warning_banner'))).dy,
        lessThan(tester.getTopLeft(option).dy),
      );
      await tester.scrollUntilVisible(option, 120);
      await tester.pumpAndSettle();
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(find.text('Изменить функцию организации?'), findsOneWidget);
      expect(find.text('Домов с изменением баланса: 1'), findsOneWidget);
      expect(find.text('• Дом без котельной'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(server.calls.any((call) => call.startsWith('PATCH')), isFalse);
    },
  );

  for (final width in [320.0, 360.0, 390.0]) {
    testWidgets('Фильтры управления жильцами и объявлений на ширине $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final server = FakeAdapter()
        ..on('GET', '/api/v1/residents', (_) => const FakeReply(200, []))
        ..on(
          'GET',
          '/api/v1/residents/pending-count',
          (_) => const FakeReply(200, {'count': 0}),
        )
        ..on(
          'GET',
          '/api/v1/announcements',
          (_) => const FakeReply(200, {'items': [], 'active_count': 123}),
        );
      Widget app(Widget screen) => ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(server)),
          permissionStateProvider.overrideWithBuild(
            (_, _) => const PermissionSnapshot(
              isLoaded: true,
              permissions: {
                PermissionKey.announcementCreate: true,
                PermissionKey.residentCreate: true,
              },
            ),
          ),
        ],
        child: MaterialApp(home: screen),
      );
      await tester.pumpWidget(app(const ResidentsManagementScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Всего жильцов: 0'), findsOneWidget);
      expect(find.text('Активные').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Активные'));
      await tester.pumpAndSettle();
      expect(server.requests.last.queryParameters['status'], 'ACTIVE');
      expect(find.text('Найдено: 0'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(app(const AnnouncementsManagementScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Объявления жильцам'), findsOneWidget);
      expect(find.textContaining('Активные').hitTestable(), findsOneWidget);
      expect(find.byTooltip('Создать объявление'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  group('Сброс прав', () {
    late FakeAdapter server;
    const reset = '/api/v1/permissions/42/reset';
    const preset = {
      'role_key': 'OPERATOR',
      'display_name': 'Оператор',
      'permissions': {'account.read': false, 'account.create': true},
    };
    setUp(() {
      server = FakeAdapter()
        ..on(
          'GET',
          '/api/v1/permissions/registry',
          (_) => const FakeReply(200, {
            'items': [
              {
                'category': 'account',
                'description': 'Просмотр счетов',
                'key': 'account.read',
              },
              {
                'category': 'account',
                'description': 'Создание счетов',
                'key': 'account.create',
              },
            ],
          }),
        )
        ..on(
          'GET',
          '/api/v1/permissions/42',
          (_) => const FakeReply(200, {
            'role': 'OPERATOR',
            'permissions': {'account.read': true, 'account.create': false},
          }),
        )
        ..on(
          'GET',
          '/api/v1/permissions/presets',
          (_) => const FakeReply(200, [preset]),
        )
        ..on('POST', reset, (_) => const FakeReply(200, {}));
    });

    Widget editor([String name = 'Анна Иванова']) => ProviderScope(
      overrides: [
        dioProvider.overrideWithValue(fakeDio(server)),
        currentUserIdProvider.overrideWithValue(1),
        isOfflineProvider.overrideWithValue(false),
      ],
      child: MaterialApp(
        home: PermissionEditorScreen(userId: 42, userName: name),
      ),
    );

    for (final width in [320.0, 375.0]) {
      testWidgets('Сотрудник различим после изменения права и прокрутки на $width', (tester) async {
        const name = 'Проверочный-Длиннофамильский Иннокентий Александрович Второй';
        tester.view.physicalSize = Size(width, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(editor(name));
        await tester.pumpAndSettle();
        final identity = find.text('Сотрудник: $name');
        final top = tester.getTopLeft(identity);
        await tester.ensureVisible(find.text('Создание'));
        await tester.tap(find.text('Создание'));
        await tester.pumpAndSettle();
        expect(find.text('Сохранить'), findsOneWidget);
        await tester.drag(find.byType(ListView).last, const Offset(0, -350));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(identity), top);
        expect(tester.getBottomLeft(identity).dy, lessThan(226));
        expect(tester.widget<Text>(identity).maxLines, isNull);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
      'Диалог показывает изменения сохранённых прав, отмена оставляет черновик',
      (tester) async {
        await tester.pumpWidget(editor());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Создание'));
        await tester.pumpAndSettle();
        expect(find.text('Сохранить'), findsOneWidget);
        await tester.tap(find.text('Сбросить'));
        await tester.pumpAndSettle();
        expect(find.text('Анна Иванова'), findsOneWidget);
        expect(find.text('Пресет: Оператор'), findsOneWidget);
        expect(find.text('Роль: OPERATOR'), findsOneWidget);
        expect(find.text('Будет запрещено'), findsOneWidget);
        expect(find.text('• Лицевые счета — Просмотр'), findsOneWidget);
        expect(find.text('Будет разрешено'), findsOneWidget);
        expect(find.text('• Лицевые счета — Создание'), findsOneWidget);
        expect(find.textContaining('Несохранённые правки'), findsOneWidget);
        expect(server.calls, isNot(contains('POST $reset')));
        await tester.tap(find.text('Отмена'));
        await tester.pumpAndSettle();
        expect(find.text('Сохранить'), findsOneWidget);
        expect(
          tester
              .widgetList<SwitchListTile>(find.byType(SwitchListTile))
              .every((tile) => tile.value),
          isTrue,
        );
        expect(server.calls, isNot(contains('POST $reset')));
        await tester.tap(find.text('Сбросить'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Сбросить права'));
        await tester.pumpAndSettle();
        expect(
          server.calls.where((call) => call == 'POST $reset'),
          hasLength(1),
        );
        expect(find.text('Сохранить'), findsNothing);
      },
    );

    testWidgets('Без пресета сброс на сервер не отправляется', (tester) async {
      server.on(
        'GET',
        '/api/v1/permissions/presets',
        (_) => const FakeReply(200, []),
      );
      await tester.pumpWidget(editor());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сбросить'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Права не изменены'), findsOneWidget);
      expect(server.calls, isNot(contains('POST $reset')));
    });
  });
}
