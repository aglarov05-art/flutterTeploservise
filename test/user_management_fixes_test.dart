import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/widgets/create_user_sheet.dart';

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

      // Подписываемся, чтобы провайдер оставался активным
      final sub = container.listen(usersWithPresenceProvider, (_, _) {});
      addTearDown(sub.close);

      await Future<void>.delayed(const Duration(milliseconds: 50));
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
      await TenantService.setOrganization(2);
      container.read(currentOrganizationProvider.notifier).set(2);

      await Future<void>.delayed(const Duration(milliseconds: 50));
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
}
