import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/providers/incident_card_settings.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/widgets/incident_card.dart';
import 'package:teploservice_flutter/widgets/incident_card_settings_sheet.dart';

void main() {
  group('IncidentCardSettings', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('по умолчанию description и lastChatMessage включены', () {
      expect(kIncidentCardFieldDefaults['description'], isTrue);
      expect(kIncidentCardFieldDefaults['lastChatMessage'], isTrue);
      final keys = kIncidentCardFields.map((f) => f.key).toList();
      expect(keys, containsAll(['description', 'lastChatMessage']));
    });

    test('переключение сохраняется в SharedPreferences и сбрасывается', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(incidentCardSettingsProvider.notifier);
      notifier.toggle('description', false);
      notifier.toggle('lastChatMessage', false);

      expect(container.read(incidentCardSettingsProvider)['description'], isFalse);
      expect(container.read(incidentCardSettingsProvider)['lastChatMessage'], isFalse);
      expect(notifier.hiddenCount, 2);

      // Ждём асинхронный _persist.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('incident_card_fields')!) as Map<String, dynamic>;
      expect(saved['description'], isFalse);
      expect(saved['lastChatMessage'], isFalse);

      notifier.resetToDefaults();
      expect(container.read(incidentCardSettingsProvider)['description'], isTrue);
      expect(container.read(incidentCardSettingsProvider)['lastChatMessage'], isTrue);
      expect(notifier.hiddenCount, 0);
    });

    test('старые сохранённые настройки без новых ключей оставляют их видимыми', () async {
      SharedPreferences.setMockInitialValues({
        'incident_card_fields': jsonEncode({'timestamp': false, 'location': false}),
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(incidentCardSettingsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final state = container.read(incidentCardSettingsProvider);
      expect(state['timestamp'], isFalse);
      expect(state['location'], isFalse);
      expect(state['description'], isTrue);
      expect(state['lastChatMessage'], isTrue);
    });
  });

  group('IncidentCard и IncidentCardSettingsSheet', () {
    Widget wrap(Widget child) => ProviderScope(
          child: MaterialApp(home: Scaffold(body: child)),
        );

    testWidgets('карточка показывает описание и последнее сообщение чата', (tester) async {
      await tester.pumpWidget(wrap(
        const SingleChildScrollView(
          child: IncidentCard(
            title: 'Авария на трассе',
            location: 'ул. Пушкина, 25',
            timestamp: '10:00',
            statusText: 'Открыт',
            isStatusActive: true,
            affectedPopulationCount: 120,
            description: 'Прорыв трубы у первого подъезда',
            lastChatMessageText: 'Бригада выехала на место',
            lastChatMessageAuthor: 'Иванов И.',
            lastChatMessageTime: '10:15',
            fieldVisibility: {
              'description': true,
              'lastChatMessage': true,
            },
          ),
        ),
      ));

      expect(find.text('Прорыв трубы у первого подъезда'), findsOneWidget);
      expect(find.text('Бригада выехала на место'), findsOneWidget);
      expect(find.text('Иванов И.'), findsOneWidget);
      expect(find.text('10:15'), findsOneWidget);
    });

    testWidgets('выключенные поля скрываются в карточке', (tester) async {
      await tester.pumpWidget(wrap(
        const SingleChildScrollView(
          child: IncidentCard(
            title: 'Авария на трассе',
            location: 'ул. Пушкина, 25',
            timestamp: '10:00',
            statusText: 'Открыт',
            isStatusActive: true,
            affectedPopulationCount: 120,
            description: 'Скрытое описание',
            lastChatMessageText: 'Скрытое сообщение чата',
            lastChatMessageAuthor: 'Иванов И.',
            fieldVisibility: {
              'description': false,
              'lastChatMessage': false,
            },
          ),
        ),
      ));

      expect(find.text('Скрытое описание'), findsNothing);
      expect(find.text('Скрытое сообщение чата'), findsNothing);
    });

    testWidgets('лист настроек содержит тумблеры описания и последнего сообщения', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(wrap(const IncidentCardSettingsSheet()));
      await tester.pumpAndSettle();

      expect(find.text('Описание инцидента'), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(find.text('Последнее сообщение чата'), findsOneWidget);
    });
  });

  group('IncidentResponse.lastComment и SyncRepository', () {
    late AppDatabase db;
    late SyncRepository repo;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      repo = SyncRepository(db);
    });

    tearDown(() => db.close());

    test('fromJson разбирает last_comment и null', () {
      final withComment = IncidentResponse.fromJson({
        'id': 42,
        'title': 'Порыв',
        'description': 'Течь в подвале',
        'last_comment': {
          'id': 77,
          'incident_id': 42,
          'text': 'Перекрыли стояк',
          'created_at': '2026-11-22T01:00:00Z',
          'user_id': 5,
          'author': {
            'id': 5,
            'first_name': 'Иван',
            'last_name': 'Петров',
            'full_name': 'Иван Петров',
          },
        },
      });
      expect(withComment.lastComment, isNotNull);
      expect(withComment.lastComment!.id, 77);
      expect(withComment.lastComment!.text, 'Перекрыли стояк');
      expect(withComment.lastComment!.displayName, 'Петров Иван');

      final withoutComment = IncidentResponse.fromJson({
        'id': 43,
        'title': 'Без чата',
        'last_comment': null,
      });
      expect(withoutComment.lastComment, isNull);
    });

    test('upsertIncidents(reconcileLastComments: true) сохраняет и очищает lastComment в Drift', () async {
      final inc1 = IncidentResponse(
        id: 10,
        title: 'Инцидент 10',
        description: 'Описание 10',
        lastComment: IncidentComment(
          id: 501,
          incidentId: 10,
          text: 'Первое сообщение',
          createdAt: '2026-11-22T01:10:00Z',
          userId: 2,
          senderName: 'Диспетчер',
        ),
      );
      await repo.upsertIncidents([inc1], reconcileLastComments: true);

      var list = await repo.watchAllIncidents().first;
      expect(list.single.lastComment?.text, 'Первое сообщение');
      expect(list.single.lastComment?.displayName, 'Диспетчер');

      // После удаления комментария на сервере reconcile очищает устаревший.
      final inc1Cleared = IncidentResponse(
        id: 10,
        title: 'Инцидент 10',
        description: 'Описание 10',
        lastComment: null,
      );
      await repo.upsertIncidents([inc1Cleared], reconcileLastComments: true);

      list = await repo.watchAllIncidents().first;
      expect(list.single.lastComment, isNull);
    });
  });
}
