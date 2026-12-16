import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/gis_appeal_deadline.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_header_card.dart';

void main() {
  final pulse = find.byKey(const Key('gis_reply_overdue_pulse'));
  final registered = DateTime(2020, 2, 20, 10, 4).toUtc().toIso8601String();

  Future<void> show(
    WidgetTester t, {
    String? status = 'В работе',
    bool noDate = false,
    bool noReply = false,
    bool reduceMotion = false,
    bool recent = false,
  }) async {
    t.view.physicalSize = const Size(320, 650);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final incident = IncidentResponse(
      id: 8,
      title: 'Проверка освещения',
      status: IncidentStatus.closed,
      createdAt: '2021-08-03T08:30:00',
      gisAppealGuid: 'test',
      gisAppealStatus: status,
      gisAppealDate: noDate
          ? null
          : recent
          ? DateTime.now().toUtc().toIso8601String()
          : registered,
      gisAnswerNotRequired: noReply,
      gisDueDate: '01.01.2014',
      gisAnswerText: 'Черновик',
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [usersMapProvider.overrideWithValue(const AsyncData({}))],
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              disableAnimations: reduceMotion,
              textScaler: const TextScaler.linear(1.4),
            ),
            child: Scaffold(
              body: SingleChildScrollView(
                child: IncidentHeaderCard(incident: incident),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump();
    expect(t.takeException(), isNull);
  }

  testWidgets('Яркость меняется только до подтверждения ответа в ГИС', (
    t,
  ) async {
    await show(t);
    expect(find.text('Ответ просрочен'), findsOneWidget);
    expect(find.text('01.03.2020 10:04'), findsOneWidget);
    expect(find.textContaining('03.08.2021'), findsNothing);
    expect(find.textContaining('01.01.2014'), findsNothing);
    await t.pump(const Duration(milliseconds: 1500));
    expect(t.widget<AnimatedOpacity>(pulse).opacity, lessThan(1));
    await show(t, reduceMotion: true);
    await t.pump(const Duration(milliseconds: 1500));
    expect(t.widget<AnimatedOpacity>(pulse).opacity, 1);
    expect(find.text('Ответ просрочен'), findsOneWidget);
    for (final status in ['Исполнено', 'Закрыто']) {
      await show(t, status: status);
      expect(find.text(status), findsOneWidget);
      expect(find.byType(GisAppealDeadline), findsNothing);
      expect(pulse, findsNothing);
      expect(find.textContaining('Просрочен'), findsNothing);
    }
  });

  testWidgets(
    'Закрытие в Teplo4 без статуса на портале сохраняет контроль срока',
    (t) async {
      await show(t, status: null);
      expect(find.text('Закрыт в Teplo4'), findsOneWidget);
      expect(find.text('Ответ просрочен'), findsOneWidget);
      expect(pulse, findsOneWidget);
    },
  );

  testWidgets('Отзыв отличается от исполнения и не требует ответа', (t) async {
    await show(t, status: '  ОТОЗВАНО ');
    expect(find.text('Отозвано'), findsOneWidget);
    expect(find.text('Исполнено'), findsNothing);
    expect(find.byType(GisAppealDeadline), findsNothing);
    expect(pulse, findsNothing);
  });

  testWidgets('Для свежего обращения показан срок без пульсации', (t) async {
    await show(t, recent: true);
    expect(find.text('Ответить до'), findsOneWidget);
    expect(find.text('Закрыт'), findsNothing);
    expect(pulse, findsNothing);
  });

  testWidgets('Без даты регистрации срок не подменяется датой загрузки', (
    t,
  ) async {
    await show(t, noDate: true);
    expect(find.text('Дата не указана'), findsOneWidget);
    expect(find.text('Срок ответа не рассчитан'), findsOneWidget);
    expect(find.textContaining('03.08.2021'), findsNothing);
    expect(pulse, findsNothing);
  });

  testWidgets('ГИС не требует ответа, поэтому предупреждения нет', (t) async {
    await show(t, noReply: true);
    expect(find.text('Ответ не требуется'), findsOneWidget);
    expect(find.byType(GisAppealDeadline), findsNothing);
    expect(pulse, findsNothing);
  });
}
