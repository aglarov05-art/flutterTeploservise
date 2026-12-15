import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/activity_models.dart';
import 'package:teploservice_flutter/providers/activity_providers.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_activity_card.dart';

class _Feed extends IncidentActivityFeed {
  final IncidentActivity activity;
  _Feed(this.activity);
  @override
  Future<List<IncidentActivity>> build(int incidentId) async => [activity];
}

Future<void> _open(
  WidgetTester tester,
  Map<String, dynamic> changes, {
  String action = 'update',
  String entity = 'incident',
}) async {
  final activity = IncidentActivity.fromJson({
    'id': 12,
    'entity_type': entity,
    'action_type': action,
    'entity_id': 2395,
    'user_id': 3,
    'user_name': 'Диспетчер',
    'timestamp': '2026-12-15T17:10:01',
    'changes': changes,
  });
  tester.view.physicalSize = const Size(320, 840);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        incidentActivityFeedProvider(2395).overrideWith(() => _Feed(activity)),
        usersMapProvider.overrideWithValue(const AsyncData({})),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: IncidentActivityCard(incidentId: 2395),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void main() {
  for (final (entity, action, label) in [
    ('incident_comment', 'create', 'Оставил комментарий'),
    ('comment', 'update', 'Изменил комментарий'),
    ('incident_comment', 'delete', 'Удалил комментарий'),
    ('incident_photo', 'create', 'Добавил фото'),
    ('incident_attachment', 'delete', 'Удалил вложение'),
  ]) {
    testWidgets('История отличает $entity / $action от инцидента', (
      tester,
    ) async {
      await _open(
        tester,
        {'parent_type': 'incident', 'parent_id': 2395},
        action: action,
        entity: entity,
      );
      expect(find.text(label), findsOneWidget);
      expect(find.text('Создал инцидент'), findsNothing);
      expect(find.text('Удалил инцидент'), findsNothing);
      expect(find.text('Изменил параметры инцидента'), findsNothing);
      expect(find.textContaining('parent_id'), findsNothing);
    });
  }

  testWidgets(
    'Данные карточки рядом со сменой статуса не считаются переходом из пустого поля',
    (tester) async {
      await _open(tester, {
        'title': 'Учебная заявка',
        'severity': '3',
        'description': 'Учебное описание',
        'status': {'old': 'open', 'new': 'in_progress'},
      });
      expect(find.textContaining('Пусто →'), findsNothing);
      expect(find.text('Перевёл в работу'), findsOneWidget);
      expect(find.text('Данные без сравнения'), findsOneWidget);
      expect(find.textContaining('Статус: Открыт → В работе'), findsOneWidget);
      expect(find.textContaining('Название: Учебная заявка'), findsOneWidget);
      expect(find.textContaining('Серьёзность: 3'), findsOneWidget);
      expect(find.textContaining('Описание: Учебное описание'), findsOneWidget);
    },
  );

  testWidgets(
    'Текущий статус не выдаётся за закрытие при редактировании описания',
    (tester) async {
      await _open(tester, {
        'status': 'closed',
        'title': 'Учебная заявка',
        'severity': '3',
        'description': {'old': 'Причина 1', 'new': 'Причина 2'},
      });
      expect(find.textContaining('закрыл инцидент'), findsNothing);
      expect(find.text('Изменил параметры инцидента'), findsOneWidget);
      expect(
        find.textContaining('Описание: Причина 1 → Причина 2'),
        findsOneWidget,
      );
      expect(find.textContaining('Статус: Закрыт'), findsOneWidget);
    },
  );

  testWidgets('Указанное явно пустое значение и очистка остаются в истории', (
    tester,
  ) async {
    await _open(tester, {
      'title': {'old': null, 'new': 'Заявка'},
      'description': {'old_value': 'Убрано', 'new_value': null},
      'severity': {'old': '1', 'new': '3'},
    });
    expect(find.textContaining('Название: Пусто → Заявка'), findsOneWidget);
    expect(find.textContaining('Описание: Убрано → Пусто'), findsOneWidget);
    expect(find.textContaining('Серьёзность: 1 → 3'), findsOneWidget);
  });

  testWidgets('В записи о создании имя и статус остаются видимыми', (
    tester,
  ) async {
    await _open(tester, {
      'title': 'Учебная заявка',
      'status': 'open',
    }, action: 'create');
    expect(find.text('Создал инцидент'), findsOneWidget);
    expect(find.textContaining('Название: Учебная заявка'), findsOneWidget);
    expect(find.textContaining('Статус: Открыт'), findsOneWidget);
    expect(find.textContaining('Пусто →'), findsNothing);
  });

  testWidgets(
    'Одна и та же секунда с разными смещениями не меняет время начала',
    (tester) async {
      await _open(tester, {
        'started_at': {
          'old': '2026-12-15T17:05:07.12+03:00',
          'new': '2026-12-15T14:05:07.120000Z',
        },
        'status': {'old': 'in_progress', 'new': 'closed'},
        '_entity_name': 'Учебная заявка',
      });
      expect(find.textContaining('Начало:'), findsNothing);
      expect(find.text('Закрыл инцидент'), findsOneWidget);
      expect(find.textContaining('Статус: В работе → Закрыт'), findsOneWidget);
    },
  );

  testWidgets('Разные секунды внутри минуты и доли секунды видны', (
    tester,
  ) async {
    await _open(tester, {
      'started_at': {
        'old': '2026-12-15T17:05:07',
        'new': '2026-12-15T17:05:48',
      },
      'finished_at': {
        'old': '2026-12-15T17:10:01.123456',
        'new': '2026-12-15T17:10:01.123458',
      },
    });
    for (final value in [
      '17:05:07',
      '17:05:48',
      '17:10:01.123456',
      '17:10:01.123458',
    ]) {
      expect(find.textContaining(value), findsOneWidget);
    }
  });

  testWidgets(
    'Одинаковые первые 44 символа не скрывают фактическую правку описания',
    (tester) async {
      const prefix = 'Дежурный сообщил, что повреждение обнаружено у дома ';
      await _open(tester, {
        'description': {'old': '${prefix}15', 'new': '${prefix}16'},
      });
      expect(find.textContaining('дома 15'), findsOneWidget);
      expect(find.textContaining('дома 16'), findsOneWidget);
    },
  );

  testWidgets('Отметка «Решён» с правкой описания не называется закрытием', (
    tester,
  ) async {
    await _open(tester, {
      'status': {'old': 'in_progress', 'new': 'resolved'},
      'description': {'old': 'Заявка', 'new': 'Устранено'},
    });
    expect(find.textContaining('закрыл инцидент'), findsNothing);
    expect(find.text('Отметил инцидент решённым'), findsOneWidget);
    expect(find.textContaining('В работе → Решён'), findsOneWidget);
    expect(find.textContaining('Заявка → Устранено'), findsOneWidget);
  });

  testWidgets('Сведения без old и неоднозначное время не скрываются', (
    tester,
  ) async {
    await _open(tester, {
      'title': {'new': 'Уточнение'},
      'started_at': {
        'old': '2026-12-15T17:05:00',
        'new': '2026-12-15T17:05:00Z',
      },
    });
    expect(find.textContaining('Пусто →'), findsNothing);
    expect(find.textContaining('Название: Уточнение'), findsOneWidget);
    expect(find.textContaining('Начало:'), findsOneWidget);
  });
}
