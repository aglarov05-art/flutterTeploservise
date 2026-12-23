import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/user_role.dart';
import 'package:teploservice_flutter/screens/action_log_list_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/device_id_service.dart';
import 'package:teploservice_flutter/services/realtime_service.dart';
import 'package:teploservice_flutter/services/realtime_transport.dart';
import 'package:teploservice_flutter/services/secure_storage_service.dart';
import 'package:teploservice_flutter/widgets/websocket_diagnostics_sheet.dart';

class _ConnectedSocket extends RealtimeService {
  _ConnectedSocket(RealtimeTransport transport)
    : super(
        SecureStorageService(),
        DeviceIdService(SecureStorageService()),
        transport: transport,
      );

  @override
  bool get isConnected => true;
}

class _FakeActionLogService extends Fake implements ActionLogService {
  @override
  Future<void> requestFlush() async {}

  @override
  Future<List<ActionLogEntry>> getActionLogs({
    int limit = 50,
    int offset = 0,
    int? userId,
    String? entityType,
    String? actionType,
    String? search,
    DateTime? dateFrom,
    DateTime? dateTo,
  }) async {
    return [
      ActionLogEntry(
        id: 1,
        userId: 28,
        userName: 'Шамиль Агларов',
        entityType: 'user',
        actionType: 'login',
        message: 'Вход в систему',
        timestamp: DateTime(2026, 11, 22, 3, 45),
      ),
      ActionLogEntry(
        id: 2,
        userId: 28,
        userName: 'Шамиль Агларов',
        entityType: 'user',
        actionType: 'logout',
        message: 'Выход из системы',
        timestamp: DateTime(2026, 11, 22, 3, 40),
      ),
    ];
  }

  @override
  Future<List<ActionLogUser>> getActionLogUsers() async => [
        ActionLogUser(id: 28, username: 'admTeplo', fullName: 'Шамиль Агларов'),
      ];
}

void main() {
  group('WebSocket diagnostics helpers', () {
    test('describeDisconnectReason переводит коды WebSocket на русский', () {
      final r1006 = describeDisconnectReason('client_disconnect_1006');
      expect(r1006.label, 'Обрыв сети / фон');
      expect(r1006.hint, contains('1006'));
      expect(r1006.isNormal, isFalse);

      final r1000 = describeDisconnectReason('client_disconnect_1000');
      expect(r1000.label, 'Штатное закрытие');
      expect(r1000.isNormal, isTrue);

      final timeout = describeDisconnectReason('keepalive_timeout');
      expect(timeout.label, contains('Таймаут'));

      final custom = describeDisconnectReason('client_disconnect_4001');
      expect(custom.label, contains('4001'));
    });

    test('formatWsDeviceLabel и shortDeviceId формируют аккуратные подписи', () {
      expect(
        formatWsDeviceLabel(model: 'iPhone 16 Pro', os: 'iOS 18.5'),
        'iPhone 16 Pro · iOS 18.5',
      );
      expect(formatWsDeviceLabel(type: 'windows'), 'Windows ПК');
      expect(formatWsDeviceLabel(), 'Устройство');
      expect(shortDeviceId('3518624d-0aa7-440d-b34e-afbf2dacd663'), '3518624d');
      expect(shortDeviceId(''), '—');
    });
  });

  group('WebSocketDiagnosticsSheet widget', () {
    testWidgets('v3 показывает получение, ошибку и повтор до записи изменений', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final transport = RealtimeTransport(() => 12);
      final socket = _ConnectedSocket(transport);
      addTearDown(socket.dispose);
      final first = Completer<void>();
      var attempts = 0;
      transport.bind((
        _, {
        required recovery,
        required entityIds,
        required actionHead,
      }) async {
        if (++attempts == 1) await first.future;
      });
      transport.open('https://diagnostics.test', (_) {});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeTransportProvider.overrideWithValue(transport),
            realtimeServiceProvider.overrideWithValue(socket),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: WebSocketDiagnosticsSheet(
                cursorLoader: () async => 5,
                statsLoader: () async => {'local_only': true},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Ждём подключения'), findsOneWidget);
      transport.handle({
        'v': 3, 'type': 'ready', 'organization_id': 12, 'user_id': 4, 'replay': true,
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('Подписка v3 запрошена'), findsOneWidget);
      final page = {
        'v': 3, 'type': 'changes', 'organization_id': 12,
        'epoch': 'e', 'after': 0, 'through': 1, 'head': 1,
        'effects': {'incident': null},
      };
      transport.handle({...page, 'organization_id': 99});
      expect(socket.incomingEventsCount, 0);
      transport.handle(page);
      await tester.pumpAndSettle();
      expect(find.textContaining('Применяем изменения'), findsOneWidget);
      expect(socket.incomingEventsCount, 1);
      expect(socket.lastEventAt, isNotNull);
      expect(socket.ackedMessagesCount, 0);
      first.completeError(StateError('token=secret'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.textContaining('Не удалось применить'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('повторных запросов 1'), findsOneWidget);
      expect(socket.ackedMessagesCount, 0);
      transport.handle(page);
      await tester.pumpAndSettle();
      expect(find.textContaining('получено 2 · применено 1'), findsOneWidget);
      expect(find.textContaining('Не удалось применить'), findsNothing);
      expect(socket.ackedMessagesCount, 1);
      expect(socket.incomingEventsCount, 2);
      transport.detach();
      expect(socket.incomingEventsCount, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('На 320×568 длинные подписи показателей переносятся целиком', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: WebSocketDiagnosticsSheet(
                cursorLoader: () async => null,
                statsLoader: () async => {
                  'summary': {
                    'online_users': 1,
                    'online_devices': 1,
                    'pending_messages': 0,
                    'total_disconnects': 0,
                  },
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final label in ['Сотрудников онлайн', 'В очереди доставки']) {
        final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
        expect(paragraph.overflow, isNot(TextOverflow.ellipsis));
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: label.length),
        );
        expect(boxes.last.top, greaterThan(boxes.first.top), reason: label);
        expect(boxes.last.bottom, lessThanOrEqualTo(paragraph.size.height));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('отображает обогащённый ответ без переполнений и сырых ID', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: WebSocketDiagnosticsSheet(
                cursorLoader: () async => null,
                statsLoader: () async => {
                  'summary': {
                    'online_users': 1,
                    'online_devices': 1,
                    'pending_messages': 0,
                    'total_disconnects': 1,
                    'redis_connected': true,
                    'worker_id': 'worker-abc12345',
                  },
                  'connections': [
                    {
                      'user_id': 28,
                      'full_name': 'Агларов Шамиль',
                      'username': 'admTeplo',
                      'role': 'ADMIN',
                      'role_label': 'Администратор',
                      'position': 'Директор',
                      'avatar_url': null,
                      'devices': [
                        {
                          'device_id': '3518624d-0aa7-440d-b34e-afbf2dacd663',
                          'device_model': 'iPhone 16 Pro',
                          'device_os': 'iOS 18.5',
                          'device_type': 'Phone',
                          'pending_count': 0,
                        },
                      ],
                    },
                  ],
                  'reasons_summary': [
                    {
                      'code': 'client_disconnect_1006',
                      'label': 'Обрыв сети / фон',
                      'hint':
                          'Потеря интернета или ОС усыпила приложение в фоне (код 1006)',
                      'count': 1,
                    },
                  ],
                  'recent_disconnects': [
                    {
                      'user_id': 28,
                      'full_name': 'Агларов Шамиль',
                      'username': 'admTeplo',
                      'device_id': '3518624d-0aa7-440d-b34e-afbf2dacd663',
                      'device_model': 'iPhone 16 Pro',
                      'device_os': 'iOS 18.5',
                      'device_type': 'Phone',
                      'reason': 'client_disconnect_1006',
                      'reason_label': 'Обрыв сети / фон',
                      'reason_hint':
                          'Потеря интернета или ОС усыпила приложение в фоне (код 1006)',
                      'timestamp': '2026-11-21T23:56:15',
                    },
                  ],
                },
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // KPI карточки без обрывов слов
      expect(find.text('Сотрудников онлайн'), findsOneWidget);
      expect(find.text('Устройств в сети'), findsOneWidget);
      expect(find.text('В очереди доставки'), findsOneWidget);
      expect(find.text('Разрывов связи'), findsOneWidget);

      // Человекочитаемый сотрудник + роль + устройство
      expect(find.text('Агларов Шамиль'), findsAtLeastNWidgets(1));
      expect(find.text('Администратор'), findsOneWidget);
      expect(find.text('iPhone 16 Pro · iOS 18.5'), findsOneWidget);
      expect(find.text('ID 3518624d-0aa7-440d-b34e-afbf2dacd663'), findsOneWidget);
      expect(find.textContaining('Пользователь #28'), findsNothing);

      // Русская расшифровка причины
      expect(find.text('Обрыв сети / фон'), findsAtLeastNWidgets(1));
      expect(find.textContaining('Redis активен'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('поддерживает legacy-ответ сервера через локальный кэш пользователей', (
      tester,
    ) async {
      final cachedUser = APIUserResponse(
        id: 28,
        username: 'admTeplo',
        email: 'adm@teplo.ru',
        firstName: 'Шамиль',
        lastName: 'Агларов',
        role: UserRole.admin,
        createdAt: '2026-01-01T00:00:00Z',
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: WebSocketDiagnosticsSheet(
                fallbackUsers: [cachedUser],
                cursorLoader: () async => null,
                statsLoader: () async => {
                  'active_connections': {
                    'total_users': 1,
                    'total_devices': 1,
                    'users': {
                      '28': ['3518624d-0aa7-440d-b34e-afbf2dacd663'],
                    },
                  },
                  'disconnect_stats': {
                    'total_disconnects': 1,
                    'pending_messages_count': 0,
                    'stats_by_reason': {'client_disconnect_1006': 1},
                    'recent_disconnects': [
                      {
                        'user_id': 28,
                        'device_id': '3518624d-0aa7-440d-b34e-afbf2dacd663',
                        'reason': 'client_disconnect_1006',
                        'timestamp': '2026-11-21T23:56:15',
                      },
                    ],
                  },
                  'pending_messages': {},
                },
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('Агларов Шамиль'), findsAtLeastNWidgets(1));
      expect(find.text('Обрыв сети / фон'), findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);
    });
  });

  group('ActionLogListScreen login/logout', () {
    testWidgets('показывает Вход и Выход в списке и фильтре действий', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            actionLogServiceProvider.overrideWithValue(_FakeActionLogService()),
          ],
          child: const MaterialApp(
            home: ActionLogListScreen(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('Вход в систему'), findsOneWidget);
      expect(find.text('Выход из системы'), findsOneWidget);

      expect(find.text('Все объекты'), findsOneWidget);
      expect(find.text('Все действия'), findsOneWidget);
      await tester.tap(find.text('Все действия'));
      await tester.pumpAndSettle();

      expect(find.text('Вход'), findsWidgets);
      expect(find.text('Выход'), findsWidgets);
    });
  });
}
