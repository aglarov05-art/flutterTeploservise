import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/screens/permission_editor_screen.dart';
import 'package:teploservice_flutter/screens/profile_screen.dart';
import 'package:teploservice_flutter/screens/settings_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/create_user_sheet.dart';

final employee = APIUserResponse(
  id: 42,
  username: 'tester42',
  email: 'local42@example.invalid',
  firstName: 'Анна',
  lastName: 'Тестова',
  role: UserRole.viewer,
  isActive: true,
  createdAt: '2026-01-01T00:00:00Z',
);

class _Users extends UsersNotifier {
  @override
  UsersState build() => UsersState(users: [employee], isLoading: false);
  @override
  Future<void> refresh() async {}
}

class _Device extends Fake implements DeviceIdService {}

class _Permissions extends PermissionStateNotifier {
  _Permissions(this.keys);
  final Set<String> keys;
  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {for (final key in keys) key: true},
  );
}

class _Director {
  final bus = RealtimeEventBus();
  final dio = Dio();
  final calls = <RequestOptions>[];
  late final reply = Completer<void>();
  bool admin = false;
  bool second = false;

  _Director() {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) async {
          calls.add(request);
          final read = request.method == 'GET';
          if (!read) {
            await reply.future;
            handler.reject(
              DioException(
                requestOptions: request,
                type: DioExceptionType.badResponse,
                response: Response(
                  requestOptions: request,
                  statusCode: 422,
                  data: {'detail': 'Проверьте реквизиты сотрудника'},
                ),
              ),
            );
            return;
          }
          final data = switch (request.path) {
            '/permissions/registry' => {
              'items': [
                {
                  'category': 'account',
                  'key': 'account.read',
                  'description': 'Просмотр счетов',
                },
                {
                  'category': 'account',
                  'key': 'account.create',
                  'description': 'Создание счетов',
                },
              ],
            },
            '/permissions/42' => {
              'role': admin ? 'ADMIN' : 'OPERATOR',
              'is_admin': admin,
              'permissions': {'account.read': false, 'account.create': second},
            },
            _ => [],
          };
          handler.resolve(
            Response(requestOptions: request, statusCode: 200, data: data),
          );
        },
      ),
    );
    addTearDown(dio.close);
    addTearDown(bus.dispose);
  }

  Iterable<RequestOptions> get writes => calls.where((r) => r.method != 'GET');

  Future<void> open(
    WidgetTester t,
    Widget page, {
    Set<String> keys = const {PermissionKey.userRead},
    Size size = const Size(390, 844),
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          isOfflineProvider.overrideWithValue(false),
          currentUserIdProvider.overrideWithValue(1),
          currentUserProvider.overrideWith((_) async => employee),
          usersWithPresenceProvider.overrideWith(_Users.new),
          permissionStateProvider.overrideWith(() => _Permissions(keys)),
          realtimeEventBusProvider.overrideWithValue(bus),
          deviceIdServiceProvider.overrideWithValue(_Device()),
        ],
        child: MaterialApp(
          home: const Scaffold(body: Text('Исходный экран')),
          initialRoute: '/test',
          routes: {'/test': (_) => page},
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> editor(WidgetTester t) async {
    await open(
      t,
      const PermissionEditorScreen(userId: 42, userName: 'Анна Тестова'),
    );
    await _tap(t, find.text('Просмотр'));
    expect(find.text('Сохранить'), findsOneWidget);
  }

  Future<void> sheet(WidgetTester t, bool edit) async {
    await open(
      t,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              if (edit) {
                showEditUserSheet(context, employee);
              } else {
                showCreateUserSheet(context);
              }
            },
            child: const Text('Открыть форму'),
          ),
        ),
      ),
    );
    await _tap(t, find.text('Открыть форму'));
    if (!edit) {
      await t.enterText(
        find.widgetWithText(TextFormField, 'Логин *'),
        'localnew',
      );
      await t.enterText(
        find.widgetWithText(TextFormField, 'Email *'),
        'localnew@example.invalid',
      );
      await _tap(t, find.text('Сгенерировать'));
    }
    final notes = find.widgetWithText(TextFormField, 'Заметки');
    await t.ensureVisible(notes);
    await t.enterText(notes, 'Черновик директора');
    await t.pumpAndSettle();
    await t.tap(
      find.text(edit ? 'Сохранить изменения' : 'Создать пользователя'),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 150));
    expect(writes, hasLength(1));
  }
}

Future<void> _tap(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  await t.tap(finder);
  await t.pumpAndSettle();
}

void main() {
  late _Director api;
  setUp(() => api = _Director());

  testWidgets(
    'S11 назад предупреждает о черновике, после отмены изменений не спрашивает',
    (t) async {
      await api.editor(t);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('Выйти без сохранения?'), findsOneWidget);
      await _tap(t, find.text('Продолжить правку'));
      expect(find.text('Сохранить'), findsOneWidget);
      await _tap(t, find.text('Просмотр'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Исходный экран'), findsOneWidget);
      expect(api.writes, isEmpty);
    },
  );

  testWidgets('S11 выход с явным отказом не отправляет черновик', (t) async {
    await api.editor(t);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await _tap(t, find.text('Выйти'));
    expect(find.text('Исходный экран'), findsOneWidget);
    expect(api.writes, isEmpty);
  });

  testWidgets(
    'S11 задержка ответа блокирует изменения и системный выход, после отказа черновик доступен',
    (t) async {
      await api.editor(t);
      await t.tap(find.text('Сохранить'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 150));
      expect(api.writes.single.data, {
        'permissions': {'account.read': true},
      });
      expect(
        t
            .widgetList<SwitchListTile>(find.byType(SwitchListTile))
            .every((tile) => tile.onChanged == null),
        isTrue,
      );
      await t.binding.handlePopRoute();
      await t.pump(const Duration(milliseconds: 450));
      expect(find.byType(PermissionEditorScreen), findsOneWidget);
      api.reply.complete();
      await t.pumpAndSettle();
      expect(find.text('Сохранить'), findsOneWidget);
      expect(api.writes, hasLength(1));
    },
  );

  for (final admin in [false, true]) {
    testWidgets(
      'S12 обновить незатронутые поля и оставить локальные правки, admin=$admin',
      (t) async {
        api.admin = admin;
        await api.editor(t);
        api.second = true;
        api.bus.publish(
          RealtimeDomainEvent(
            entityType: 'user_permission',
            action: RealtimeAction.update,
            rawAction: 'update',
            parentType: 'user',
            parentId: 42,
            receivedAt: DateTime.now(),
          ),
        );
        await t.pump(const Duration(milliseconds: 250));
        await t.pumpAndSettle();
        expect(
          api.calls.where((r) => r.path == '/permissions/42'),
          hasLength(2),
        );
        expect(
          t
              .widgetList<SwitchListTile>(find.byType(SwitchListTile))
              .map((tile) => tile.value),
          [true, true],
        );
        expect(find.textContaining('не отправлены'), findsOneWidget);
        api.reply.complete();
        await _tap(t, find.text('Сохранить'));
        expect(api.writes.single.data, {
          'permissions': {'account.read': true},
        });
      },
    );
  }

  for (final edit in [false, true]) {
    testWidgets(
      'S13 защитить форму от закрытия при ожидании, редактирование=$edit',
      (t) async {
        await api.sheet(t, edit);
        final close = find.descendant(
          of: find.byType(IosFormSheetShell),
          matching: find.byIcon(Icons.close_rounded),
        );
        expect(close, findsOneWidget);
        await t.tap(close, warnIfMissed: false);
        await t.pump(const Duration(milliseconds: 450));
        expect(find.byType(IosFormSheetShell), findsOneWidget);
        await t.tapAt(const Offset(20, 15));
        await t.pump(const Duration(milliseconds: 450));
        expect(find.byType(IosFormSheetShell), findsOneWidget);
        await t.dragFrom(t.getCenter(close), const Offset(0, 640));
        await t.pump(const Duration(milliseconds: 450));
        expect(find.byType(IosFormSheetShell), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pump(const Duration(milliseconds: 450));
        expect(find.byType(IosFormSheetShell), findsOneWidget);
        api.reply.complete();
        await t.pumpAndSettle();
        await _tap(t, find.byTooltip('Закрыть'));
        expect(find.byType(IosFormSheetShell), findsNothing);
        expect(api.writes, hasLength(1));
      },
    );

    testWidgets(
      'S14 отказ виден после прокрутки до заметок, редактирование=$edit',
      (t) async {
        await api.sheet(t, edit);
        api.reply.complete();
        await t.pumpAndSettle();
        expect(
          find.text('Проверьте реквизиты сотрудника').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Черновик директора'), findsOneWidget);
        expect(api.writes, hasLength(1));
      },
    );
  }

  testWidgets(
    'S24 три подсказки для пустых полей и независимый показ каждого значения',
    (t) async {
      await api.open(t, const ProfileScreen());
      await _tap(t, find.text('Сменить пароль'));
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(3));
      for (final (index, hint) in [
        'Введите текущий пароль',
        'Введите новый пароль',
        'Повторите новый пароль',
      ].indexed) {
        await _tap(t, find.text('Сохранить'));
        expect(find.text(hint), findsWidgets);
        if (index < 2) await t.enterText(fields.at(index), 'placeholder');
      }
      await _tap(t, find.byTooltip('Показать новый пароль'));
      expect(t.widgetList<TextField>(fields).map((w) => w.obscureText), [
        true,
        false,
        true,
      ]);
      await _tap(t, find.byTooltip('Показать подтверждение'));
      expect(t.widgetList<TextField>(fields).map((w) => w.obscureText), [
        true,
        false,
        false,
      ]);
      await _tap(t, find.byTooltip('Скрыть новый пароль'));
      await _tap(t, find.byTooltip('Показать текущий пароль'));
      expect(t.widgetList<TextField>(fields).map((w) => w.obscureText), [
        false,
        true,
        false,
      ]);
      await _tap(t, find.text('Отмена'));
      expect(api.writes, isEmpty);
    },
  );

  for (final manage in [false, true]) {
    testWidgets(
      'Права на создание и матрицу не дают кнопки редактирования и журнала, расширение=$manage',
      (t) async {
        await api.open(
          t,
          const UserManagementScreen(),
          keys: {
            PermissionKey.userRead,
            if (manage) ...[
              PermissionKey.userCreate,
              PermissionKey.userManagePermissions,
            ],
          },
        );
        expect(
          find.byTooltip('Создать пользователя'),
          manage ? findsOneWidget : findsNothing,
        );
        await _tap(t, find.text('Тестова Анна'));
        expect(find.byType(UserProfileScreen), findsOneWidget);
        expect(
          find.text('Права\nдоступа'),
          manage ? findsOneWidget : findsNothing,
        );
        for (final label in [
          'Редакт.',
          'Пароль',
          'Журнал',
          'Передать\nучастки',
        ]) {
          expect(find.text(label), findsNothing);
        }
        expect(api.writes, isEmpty);
      },
    );
  }
}
