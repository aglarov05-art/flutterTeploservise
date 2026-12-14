import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/widgets/create_user_sheet.dart';
import 'package:teploservice_flutter/widgets/resident_form_sheet.dart';

import 'offline/fake_adapter.dart';

class _FakeRealtimeService extends Fake implements RealtimeService {
  final _msgCtrl = StreamController<Map<String, dynamic>>.broadcast();
  final _reconnCtrl = StreamController<void>.broadcast();

  @override
  Stream<Map<String, dynamic>> get messages => _msgCtrl.stream;

  @override
  Stream<void> get onReconnect => _reconnCtrl.stream;

  void emit(Map<String, dynamic> msg) => _msgCtrl.add(msg);

  Future<void> close() async {
    await _msgCtrl.close();
    await _reconnCtrl.close();
  }
}

void main() {
  group('CreateUserSheet helpers', () {
    test('normalizePhoneForRegister приводит форматы РФ и E.164 к чистому виду', () {
      expect(normalizePhoneForRegister(''), '');
      expect(normalizePhoneForRegister('8 (999) 123-45-67'), '+79991234567');
      expect(normalizePhoneForRegister('+7 (999) 123-45-67'), '+79991234567');
      expect(normalizePhoneForRegister('+79281112233'), '+79281112233');
    });

    test('generateStrongPassword соответствует требованиям сервера', () {
      for (int i = 0; i < 10; i++) {
        final p = generateStrongPassword();
        expect(p.length, greaterThanOrEqualTo(8));
        expect(RegExp(r'[a-zA-Z]').hasMatch(p), isTrue);
        expect(RegExp(r'\d').hasMatch(p), isTrue);
      }
    });

    test('formatRegisterError переводит 409 и валидацию на русский', () {
      final req = RequestOptions(path: '/auth/register');
      final dupUser = DioException(
        requestOptions: req,
        response: Response(
          requestOptions: req,
          statusCode: 409,
          data: {'detail': 'Username already registered'},
        ),
      );
      expect(formatRegisterError(dupUser), contains('логин уже занят'));

      final dupEmail = DioException(
        requestOptions: req,
        response: Response(
          requestOptions: req,
          statusCode: 409,
          data: {'detail': 'Email already registered'},
        ),
      );
      expect(formatRegisterError(dupEmail), contains('Email уже используется'));
    });
  });

  group('UsersNotifier multi-tenancy', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await TenantService.clear();
    });

    tearDown(() async {
      await TenantService.clear();
    });

    test('смена currentOrganizationProvider автоматически сбрасывает старых пользователей и грузит новых', () async {
      var currentBatch = [
        {
          'id': 1,
          'username': 'org1_user',
          'email': 'u1@org1.ru',
          'role': 'ADMIN',
          'is_active': true,
          'created_at': '2026-01-01T00:00:00Z',
        },
      ];
      final adapter = FakeAdapter();
      adapter.on('GET', '/api/v1/users/', (_) => FakeReply(200, currentBatch));
      adapter.on('GET', '/api/v1/users/active', (_) => const FakeReply(200, []));

      final fakeWs = _FakeRealtimeService();
      addTearDown(fakeWs.close);

      await TenantService.setOrganization(1);
      final container = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
          realtimeServiceProvider.overrideWithValue(fakeWs),
        ],
      );
      addTearDown(container.dispose);

      // Дожидаемся результата загрузки, в том числе на загруженном CI.
      var loaded = Completer<void>();
      final sub = container.listen(usersWithPresenceProvider, (_, next) {
        if (!next.isLoading && !loaded.isCompleted) loaded.complete();
      });
      addTearDown(sub.close);

      await loaded.future.timeout(const Duration(seconds: 5));
      await container.pump();
      expect(container.read(usersWithPresenceProvider).users.map((u) => u.username), ['org1_user']);

      // Переключаем организацию на 2 — старый список обязан замениться без ручного refresh()
      currentBatch = [
        {
          'id': 2,
          'username': 'org2_user',
          'email': 'u2@org2.ru',
          'role': 'OFFICE_WORKER',
          'is_active': true,
          'created_at': '2026-01-02T00:00:00Z',
        },
      ];
      loaded = Completer<void>();
      await TenantService.setOrganization(2);
      container.read(currentOrganizationProvider.notifier).set(2);

      await loaded.future.timeout(const Duration(seconds: 5));
      await container.pump();
      expect(container.read(usersWithPresenceProvider).users.map((u) => u.username), ['org2_user']);

      // Чужое WS-событие из org 1 отбрасывается
      fakeWs.emit({
        'type': 'action_sync',
        'organization_id': 1,
        'data': {
          'entity_type': 'user',
          'action_type': 'create',
          'organization_id': 1,
          'entity_data': {
            'id': 99,
            'username': 'foreign_user',
            'email': 'f@org1.ru',
            'role': 'GUEST',
            'is_active': true,
            'created_at': '2026-01-02T00:00:00Z',
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(usersWithPresenceProvider).users.map((u) => u.username), ['org2_user']);

      // Своё WS-событие create для org 2 добавляет пользователя без refresh()
      fakeWs.emit({
        'type': 'action_sync',
        'organization_id': 2,
        'data': {
          'entity_type': 'user',
          'action_type': 'create',
          'organization_id': 2,
          'entity_data': {
            'id': 3,
            'username': 'new_org2_user',
            'email': 'new@org2.ru',
            'role': 'DISPATCHER',
            'is_active': true,
            'created_at': '2026-01-03T00:00:00Z',
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        container.read(usersWithPresenceProvider).users.map((u) => u.username),
        ['org2_user', 'new_org2_user'],
      );
    });
  });

  group('CreateUserSheet UI', () {
    testWidgets('выбор роли Офисный сотрудник, генерация пароля, нормализация телефона и отправка', (tester) async {
      final adapter = FakeAdapter();
      Map<String, dynamic>? sentBody;
      adapter.on('POST', '/api/v1/auth/register', (req) {
        sentBody = Map<String, dynamic>.from(req.data as Map);
        return const FakeReply(200, {'id': 10, 'username': 'office', 'email': 'office@test.ru'});
      });
      adapter.on('GET', '/api/v1/users/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/users/active', (_) => const FakeReply(200, []));

      final fakeWs = _FakeRealtimeService();
      addTearDown(fakeWs.close);

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
          realtimeServiceProvider.overrideWithValue(fakeWs),
        ],
        child: const MaterialApp(
          home: Scaffold(body: CreateUserSheet()),
        ),
      ));
      await tester.pumpAndSettle();

      // 1. Выбираем роль «Офисный сотрудник»
      await tester.tap(find.text('Наблюдатель'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Офисный сотрудник'));
      await tester.pumpAndSettle();

      // 2. Заполняем логин, email, генерируем пароль, вводим форматированный телефон
      await tester.enterText(find.widgetWithText(TextFormField, 'Логин *'), 'office');
      await tester.enterText(find.widgetWithText(TextFormField, 'Email *'), 'office@test.ru');
      await tester.tap(find.text('Сгенерировать'));
      await tester.pumpAndSettle();

      final phoneField = find.widgetWithText(TextFormField, 'Телефон');
      await tester.ensureVisible(phoneField);
      await tester.enterText(phoneField, '8 (999) 123-45-67');

      // 3. Жмём «Создать пользователя»
      await tester.tap(find.text('Создать пользователя'));
      await tester.pumpAndSettle();

      expect(sentBody, isNotNull);
      expect(sentBody!['username'], 'office');
      expect(sentBody!['email'], 'office@test.ru');
      expect(sentBody!['role'], 'OFFICE_WORKER');
      expect(sentBody!['phone_number'], '+79991234567');
      expect((sentBody!['password'] as String).length, greaterThanOrEqualTo(8));
    });
  });

  group('EditUserSheet UI', () {
    testWidgets('предзаполняет поля включая notes, меняет роль/offline и отправляет PUT (390×844 без overflow)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final adapter = FakeAdapter();
      Map<String, dynamic>? sentBody;
      adapter.on('PUT', '/api/v1/users/42', (req) {
        sentBody = Map<String, dynamic>.from(req.data as Map);
        return FakeReply(200, {
          'id': 42,
          'username': 'ivanov',
          'email': 'ivanov@test.ru',
          'last_name': 'Иванов',
          'first_name': 'Иван',
          'phone_number': '+79281112233',
          'position': 'Инженер',
          'notes': 'Обновлённая заметка',
          'role': 'DISPATCHER',
          'is_active': true,
          'can_edit_offline': true,
          'created_at': '2026-01-01T00:00:00Z',
        });
      });
      adapter.on('GET', '/api/v1/users/', (_) => const FakeReply(200, []));
      adapter.on('GET', '/api/v1/users/active', (_) => const FakeReply(200, []));

      final fakeWs = _FakeRealtimeService();
      addTearDown(fakeWs.close);

      final user = APIUserResponse(
        id: 42,
        username: 'ivanov',
        email: 'ivanov@test.ru',
        lastName: 'Иванов',
        firstName: 'Иван',
        phoneNumber: '+79280000000',
        position: 'Инженер',
        notes: 'Старая заметка',
        role: UserRole.viewer,
        isActive: true,
        canEditOffline: false,
        createdAt: '2026-01-01T00:00:00Z',
      );

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
          realtimeServiceProvider.overrideWithValue(fakeWs),
        ],
        child: MaterialApp(
          home: Scaffold(body: EditUserSheet(user: user)),
        ),
      ));
      await tester.pumpAndSettle();

      // Заголовок и секции единого стиля
      expect(find.text('Редактировать пользователя'), findsOneWidget);
      expect(find.text('Старая заметка'), findsOneWidget);

      // Меняем роль через iOS-пикер
      await tester.tap(find.text('Наблюдатель'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Диспетчер'));
      await tester.pumpAndSettle();

      // Включаем Offline-доступ
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      // Обновляем телефон и заметки
      final phoneField = find.widgetWithText(TextFormField, 'Телефон');
      await tester.ensureVisible(phoneField);
      await tester.enterText(phoneField, '8 (928) 111-22-33');

      final notesField = find.widgetWithText(TextFormField, 'Заметки');
      await tester.ensureVisible(notesField);
      await tester.enterText(notesField, 'Обновлённая заметка');

      await tester.tap(find.text('Сохранить изменения'));
      await tester.pumpAndSettle();

      expect(sentBody, isNotNull);
      expect(sentBody!['role'], 'DISPATCHER');
      expect(sentBody!['can_edit_offline'], isTrue);
      expect(sentBody!['phone_number'], '+79281112233');
      expect(sentBody!['notes'], 'Обновлённая заметка');
    });
  });

  group('ResidentFormSheet UI', () {
    testWidgets('создание жильца: единый iOS-стиль, выбор дома/квартиры, авто-Л/С, генерация пароля и POST (390×844)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final adapter = FakeAdapter();
      Map<String, dynamic>? sentBody;
      adapter.on('GET', '/api/v1/payment-documents/locations', (_) => const FakeReply(200, [
        {'id': 7, 'name': 'ул. Красноярская, д. 35'},
      ]));
      adapter.on('GET', '/api/v1/payment-documents/', (_) => const FakeReply(200, {
        'items': [
          {'address': 'ул. Красноярская, д. 35, кв. 10', 'account_number': '00103500100'},
          {'address': 'ул. Красноярская, д. 35, кв. 12', 'account_number': '00103500120'},
        ],
      }));
      adapter.on('POST', '/api/v1/residents', (req) {
        sentBody = Map<String, dynamic>.from(req.data as Map);
        return const FakeReply(201, {'id': 99, 'username': 'res_kv10'});
      });

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ResidentFormSheet()),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Новый жилец'), findsOneWidget);
      expect(find.text('УЧЁТНЫЕ ДАННЫЕ'), findsOneWidget);
      expect(find.text('ЛИЧНЫЕ ДАННЫЕ'), findsOneWidget);
      expect(find.text('АДРЕС И ЛИЦЕВОЙ СЧЁТ'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextFormField, 'Логин *'), 'res_kv10');
      await tester.enterText(find.widgetWithText(TextFormField, 'Email *'), 'res10@mail.ru');
      await tester.tap(find.text('Сгенерировать'));
      await tester.pumpAndSettle();

      final phoneField = find.widgetWithText(TextFormField, 'Телефон');
      await tester.ensureVisible(phoneField);
      await tester.enterText(phoneField, '8 (999) 555-44-33');

      // Выбираем дом из iOS-пикера
      final housePicker = find.text('Выберите дом');
      await tester.ensureVisible(housePicker);
      await tester.tap(housePicker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ул. Красноярская, д. 35'));
      await tester.pumpAndSettle();

      // Выбираем квартиру — лицевой счёт должен подставиться автоматически
      final aptPicker = find.text('Выберите квартиру');
      await tester.ensureVisible(aptPicker);
      await tester.tap(aptPicker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('кв. 10'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Создать жильца'));
      await tester.pumpAndSettle();

      expect(sentBody, isNotNull);
      expect(sentBody!['username'], 'res_kv10');
      expect(sentBody!['email'], 'res10@mail.ru');
      expect(sentBody!['phone_number'], '+79995554433');
      expect(sentBody!['address'], 'ул. Красноярская, д. 35');
      expect(sentBody!['apartment'], '10');
      expect(sentBody!['account_number'], '00103500100');
      expect((sentBody!['password'] as String).length, greaterThanOrEqualTo(8));
    });

    testWidgets('редактирование жильца: ошибка 409 остаётся в форме, при успехе отправляет PUT', (tester) async {
      final adapter = FakeAdapter();
      var attempts = 0;
      Map<String, dynamic>? sentBody;
      adapter.on('GET', '/api/v1/payment-documents/locations', (_) => const FakeReply(200, []));
      adapter.on('PUT', '/api/v1/residents/15', (req) {
        attempts++;
        sentBody = Map<String, dynamic>.from(req.data as Map);
        if (attempts == 1) {
          return const FakeReply(409, {'detail': 'Username already registered'});
        }
        return const FakeReply(200, {'id': 15, 'username': 'res_new'});
      });

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ResidentFormSheet(
              existing: {
                'id': 15,
                'username': 'res_old',
                'email': 'old@mail.ru',
                'last_name': 'Петров',
                'first_name': 'Пётр',
                'address': 'ул. Мира, д. 1',
                'apartment': '5',
                'account_number': '12345',
                'promise_to_pay': false,
              },
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Редактировать жильца'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Логин *'), 'res_new');

      // Первая попытка → 409: форма не закрывается, показывает русский баннер
      await tester.tap(find.text('Сохранить изменения'));
      await tester.pumpAndSettle();
      expect(find.textContaining('логин уже занят'), findsOneWidget);

      // Вторая попытка → 200
      await tester.tap(find.text('Сохранить изменения'));
      await tester.pumpAndSettle();
      expect(sentBody, isNotNull);
      expect(sentBody!['username'], 'res_new');
      expect(sentBody!['last_name'], 'Петров');
    });

    testWidgets('редактирование жильца: телефон автоформатируется с +7 при открытии и вводе', (tester) async {
      final adapter = FakeAdapter();
      Map<String, dynamic>? sentBody;
      adapter.on('GET', '/api/v1/payment-documents/locations', (_) => const FakeReply(200, []));
      adapter.on('PUT', '/api/v1/residents/21', (req) {
        sentBody = Map<String, dynamic>.from(req.data as Map);
        return const FakeReply(200, {'id': 21, 'username': 'maga@mail.ru'});
      });

      await tester.pumpWidget(ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(fakeDio(adapter)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: ResidentFormSheet(
              existing: {
                'id': 21,
                'username': 'maga@mail.ru',
                'email': 'maga@mail.ru',
                'last_name': 'Магомедов',
                'first_name': 'Магомед',
                'phone_number': '+79882088886',
                'address': 'ул Красноярская, д. 31',
                'apartment': '7',
                'account_number': '00103100070',
                'promise_to_pay': false,
              },
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // Существующий телефон +79882088886 сразу отформатирован
      expect(find.text('+7 (988) 208-88-86'), findsOneWidget);

      final phoneField = find.widgetWithText(TextFormField, 'Телефон');
      await tester.ensureVisible(phoneField);

      // Ввод 10 цифр без +7 → автоподстановка +7 и маски
      await tester.enterText(phoneField, '9882088888');
      await tester.pump();
      expect(find.text('+7 (988) 208-88-88'), findsOneWidget);

      // Ввод с ведущей 8 → замена на +7
      await tester.enterText(phoneField, '89881112233');
      await tester.pump();
      expect(find.text('+7 (988) 111-22-33'), findsOneWidget);

      await tester.tap(find.text('Сохранить изменения'));
      await tester.pumpAndSettle();

      expect(sentBody, isNotNull);
      expect(sentBody!['phone_number'], '+79881112233');
    });
  });
}
