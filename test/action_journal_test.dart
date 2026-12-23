import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/action_log_models.dart';
import 'package:teploservice_flutter/screens/action_log_list_screen.dart';
import 'package:teploservice_flutter/services/action_log_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/offline_resolver_domains.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/utils/action_log_format.dart';

const _base = {
  'id': 42,
  'user_id': 3,
  'action_type': 'update',
  'entity_type': 'incident',
  'entity_id': 7,
  'timestamp': '2026-12-10T12:15:32+03:00',
};

JournalEvent _event(Map<String, dynamic> data) => JournalEvent(
  ActionLogEntry.fromJson({..._base, ...data}),
  const {3: 'Светлана', 5: 'Олег'},
);

Future<RealtimeEventBus> _open(
  WidgetTester tester,
  List<Map<String, dynamic>> rows,
) async {
  final dio = Dio();
  final bus = RealtimeEventBus();
  addTearDown(bus.dispose);
  addTearDown(dio.close);
  final requests = <RequestOptions>[];
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: switch (options.path) {
              '/action-logs/' => rows,
              '/action-logs/users' => [
                {'id': 3, 'username': 'dispatcher', 'full_name': 'Светлана'},
                {'id': 5, 'username': 'worker', 'full_name': 'Олег'},
              ],
              _ => {},
            },
          ),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        actionLogServiceProvider.overrideWithValue(ActionLogService(dio)),
        realtimeEventBusProvider.overrideWithValue(bus),
      ],
      child: const MaterialApp(home: ActionLogListScreen()),
    ),
  );
  await tester.pumpAndSettle();
  expect(
    requests
        .firstWhere((r) => r.path == '/action-logs/')
        .queryParameters['history_only'],
    true,
  );
  return bus;
}

void main() {
  test(
    'Без сети журнал учитывает часовой пояс и отделяет действия системы',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = OfflineCacheStore(db, organizationId: 1);
      await store.putRecords(OfflineCollections.actionLog, [
        const OfflineRecord('42', _base),
        OfflineRecord('43', {
          ..._base,
          'id': 43,
          'timestamp': '2026-12-10T09:30:00Z',
        }),
        OfflineRecord('44', {
          ..._base,
          'id': 44,
          'timestamp': '2026-12-10T09:30:00Z',
          'changes': {'auto_resolved': true},
        }),
      ]);
      Future<List> ids(Map<String, String> filters) async {
        final rows =
            await OfflineResolverDomains.resolve(store, '/action-logs', filters)
                as List;
        return rows.map((row) => row['id']).toList();
      }

      expect(await ids({}), [44, 43, 42]);
      expect(await ids({'user_id': '3'}), [43, 42]);
      expect(await ids({'limit': '1', 'offset': '1'}), [43]);
    },
  );

  test('Отсутствие значения, очистка и отсутствие сравнения различаются', () {
    final event = _event({
      'user_name': 'ID 3',
      'changes': {
        '_entity_name': 'Проверка сети',
        'status': 'closed',
        'assigned_to': {'old': null, 'new': 5},
        'description': {'old_value': 'Уточнить', 'new_value': null},
        'priority': {'new': 'high'},
        'floors': {'old': 3, 'new': 3},
        'is_active': {'old': true, 'new': false},
        'affected_house_ids': {
          'old': [10, 11],
          'new': [10, 12],
        },
        'affected_ids': [21, 22],
        'scope': 'app',
        'hashed_password': {'old': 'secret', 'new': 'still secret'},
        'nested': {'token': 'secret'},
      },
      'entity_data': {'title': 'Текущая карточка', 'user_name': 'Подмена'},
    });
    expect(event.author, 'Светлана');
    expect(event.title, 'Изменение инцидента #7 · Проверка сети');
    expect(event.differences.map((f) => f.summary), [
      'Исполнитель · Пусто → Олег (#5)',
      'Описание · Уточнить → Пусто',
      'Приоритет · Не записано → Высокий',
      'Активность · Да → Нет',
      'Затронутые дома · 10, 11 → 10, 12',
    ]);
    expect(event.context.map((f) => f.summary), ['Статус · Закрыт']);
  });

  test(
    'Старое событие не получает время просмотра и данные сегодняшней карточки',
    () {
      final event = _event({
        'timestamp': 'bad',
        'user_id': 0,
        'entity_data': {'title': 'Новый заголовок', 'updated_by': 5},
      });
      expect(event.author, 'Автор не записан');
      expect(event.log.formattedTime(), 'Время не записано');
      expect(event.title, 'Изменение инцидента #7');
      expect(event.preview, 'Изменённые поля не записаны');
      expect(
        ActionLogEntry.parseTimestamp('2026-12-10T09:15:32'),
        DateTime(2026, 12, 10, 9, 15, 32),
      );
      expect(
        _event({'message_details': 'Передано в аварийную службу'}).preview,
        'Передано в аварийную службу',
      );
      expect(_event({'user_id': 77}).author, 'Сотрудник #77');
      expect(
        _event({
          'changes': {'auto_resolved': true},
        }).author,
        'Система (расписание)',
      );
      expect(
        _event({
          'changes': {'source': 'whatsapp_group_bot_timeout'},
        }).author,
        'Бот WhatsApp',
      );
    },
  );

  test('В старой объединённой записи известен только автор создания', () {
    final event = _event({
      'entity_type': 'saved_location',
      'action_type': 'create',
      'user_name': ' ',
      'actor_name': 'Создатель',
      'changes': {
        'name': 'Дом',
        'floors': {'old': 3, 'new': 5},
      },
    });
    expect(event.author, 'Создатель');
    expect(event.preview, 'Создание и правки в одной записи');
  });

  test('Касса и удаление УК сохраняют нулевое значение, имя и UUID', () {
    expect(
      _event({
        'entity_type': 'cashier_operation',
        'changes': {'old_value': 50, 'new_value': 0},
      }).preview,
      'Значение · 50 → 0',
    );
    final removed = _event({
      'entity_type': 'management_company',
      'entity_id': 'a1-b2',
      'action_type': 'delete',
      'changes': {'name': 'Маяк', 'director': 'Кузнецов'},
      'field_labels': {'director': 'Директор'},
    });
    expect(removed.title, 'Удаление управляющей компании #a1-b2 · Маяк');
    expect(removed.preview, 'Директор · Кузнецов');
  });

  testWidgets(
    'На телефоне видны автор, точное время, объект и полное сравнение',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const longText =
          'Устранить повреждение трубопровода во дворе жилого дома и проверить подачу горячей воды';
      await _open(tester, [
        {
          ..._base,
          'user_name': 'Иванова Анна Петровна',
          'request_id': 'operator-4212345678901234567890123456789',
          'message': 'Обновление',
          'changes': {
            '_entity_name': 'Порыв',
            'status': {'old': 'open', 'new': 'in_progress'},
            'description': {'old': null, 'new': longText},
            'parent_type': 'boiler_house',
          },
        },
        {
          ..._base,
          'id': 41,
          'action_type': 'create',
          'changes': {'title': 'Порыв', 'status': 'open'},
        },
      ]);
      expect(find.text('Иванова Анна Петровна'), findsOneWidget);
      expect(find.text('Светлана'), findsOneWidget);
      expect(find.text('Изменение инцидента #7 · Порыв'), findsOneWidget);
      expect(find.text('Создание инцидента #7 · Порыв'), findsOneWidget);
      expect(find.text('Статус · Открыт → В работе'), findsOneWidget);
      expect(find.text('Статус · Открыт'), findsOneWidget);
      final local = DateTime.utc(2026, 12, 10, 9, 15, 32).toLocal();
      expect(
        find.text(DateFormat('dd.MM.yyyy HH:mm:ss').format(local)),
        findsNWidgets(2),
      );
      await tester.tap(find.text('Статус · Открыт → В работе'));
      await tester.pumpAndSettle();
      expect(find.text('Запись №42'), findsOneWidget);
      expect(find.text('operator-4212345678901234567890123456789'), findsOneWidget);
      expect(find.text('Иванова Анна Петровна · ID 3'), findsOneWidget);
      expect(find.text('Было'), findsNWidgets(2));
      expect(find.text('Стало'), findsNWidgets(2));
      expect(find.text('Открыт'), findsOneWidget);
      expect(find.text('В работе'), findsOneWidget);
      expect(find.text(longText), findsOneWidget);
      expect(find.text('Пусто'), findsOneWidget);
      expect(find.textContaining('parent_type'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Живое событие берёт время и автора журнала, GET не создаёт дубль',
    (tester) async {
      final rows = <Map<String, dynamic>>[];
      final bus = await _open(tester, rows);
      final payload = {
        ..._base,
        'user_name': 'Автор из журнала',
        'actor_name': 'Автор',
        'request_id': 'live-7',
        'updated_at': '2025-01-03T08:13:52Z',
        'entity_data': {'updated_at': '2025-03-15T08:13:52Z'},
        'changes': {
          'status': {'old': 'in_progress', 'new': 'resolved'},
        },
      };
      final ev = RealtimeDomainEvent.fromActionMap(payload);
      bus.publish(ev);
      await tester.pumpAndSettle();
      expect(find.text('Автор из журнала'), findsOneWidget);
      expect(find.text('Статус · В работе → Решён'), findsOneWidget);
      expect(
        find.text(ActionLogEntry.fromJson(payload).formattedTime()),
        findsOneWidget,
      );
      await tester.tap(find.text('Статус · В работе → Решён'));
      await tester.pumpAndSettle();
      expect(find.text('live-7'), findsOneWidget);
      Navigator.of(tester.element(find.text('live-7'))).pop();
      await tester.pumpAndSettle();
      rows.add(payload);
      bus.publish(ev);
      await tester.pumpAndSettle();
      bus.publish(
        RealtimeDomainEvent.fromActionMap({
          ...payload,
          'id': 41,
          'timestamp': '2026-11-02T10:00:00Z',
          'user_name': 'Автор более ранней правки',
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('Автор более ранней правки'), findsNothing);
      expect(find.text('Автор из журнала'), findsOneWidget);
      expect(find.text('Статус · В работе → Решён'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
