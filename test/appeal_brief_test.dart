import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/widgets/incident_card.dart';
import 'package:teploservice_flutter/widgets/incident_detail/incident_description_card.dart';

const topic = 'Уборка и благоустройство';
const summary = 'Просит убрать снег во дворе.';
const manual = 'Мастер назначен';
const original =
    'Добрый день! Снег во дворе не убирали уже неделю. Прошу убрать снег.';
const json = {
  'id': 42,
  'gis_appeal_guid': 'qa-42',
  'gis_text': original,
  'gis_topic': topic,
  'gis_summary': summary,
  'gis_brief_source': 'pulse',
  'description': summary,
  'status': 'resolved',
  'created_at': '2026-12-24T11:00:00Z',
};

void main() {
  test(
    'Кэш 39 сохраняет оригинал и ручной черновик, затем принимает суть с сервера',
    () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (sqlite) {
            sqlite.execute('''
        PRAGMA user_version=39;
        CREATE TABLE incidents (backend_id INTEGER PRIMARY KEY, gis_appeal_guid TEXT, gis_text TEXT, gis_answer_text TEXT, status TEXT);
        INSERT INTO incidents VALUES (37,'old','Исходный текст','Черновик ответа','open');
      ''');
          },
        ),
      );
      addTearDown(db.close);
      final repo = SyncRepository(db);
      final old = (await repo.watchIncidentById(37).first)!;
      expect(old.gisAnswerText, 'Черновик ответа');
      expect(old.gisText, 'Исходный текст');
      expect(old.gisSummary, isNull);
      await repo.upsertIncidents([IncidentResponse.fromJson(json)]);
      for (final item in [
        (await repo.watchIncidentById(42).first)!,
        (await repo.watchAllIncidents().first).singleWhere((i) => i.id == 42),
      ]) {
        expect(item.gisSummary, summary);
        expect(item.gisTopic, topic);
        expect(item.gisText, original);
        expect(item.toJson()['gis_brief_source'], 'pulse');
        expect(item.isDoneInJournal, isTrue);
      }
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'Суть, тема и заметка в журнале и карточке, 320 px, $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Widget wrap(Widget child) => MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Scaffold(body: SingleChildScrollView(child: child)),
        );
        await tester.pumpWidget(
          wrap(
            IncidentCard(
              title: 'Проблема на придомовой территории',
              statusText: 'Завершён',
              location: '',
              timestamp: '',
              isStatusActive: false,
              affectedPopulationCount: 0,
              gisAppeal: IncidentResponse.fromJson(json),
              description: summary,
            ),
          ),
        );
        expect(find.text(summary), findsOneWidget);
        expect(find.text(topic), findsOneWidget);
        expect(find.text(original), findsNothing);
        expect(tester.takeException(), isNull);
        for (final note in [summary, manual]) {
          await tester.pumpWidget(
            wrap(
              IncidentDescriptionCard(
                topic: topic,
                summary: summary,
                description: note,
                source: 'pulse',
              ),
            ),
          );
          expect(find.text('Суть обращения'), findsOneWidget);
          expect(find.text('Pulse AI'), findsOneWidget);
          expect(find.text(topic), findsOneWidget);
          expect(find.text(summary), findsOneWidget);
          expect(
            find.text(manual),
            note == manual ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
}
