import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';

void main() {
  test(
    'v37 → v38 сохраняет черновик, срок и признак обязательного ответа',
    () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (sqlite) {
            sqlite.execute('PRAGMA user_version = 37;');
            sqlite.execute('''
            CREATE TABLE incidents (
              backend_id INTEGER PRIMARY KEY, gis_answer_text TEXT, gis_appeal_guid TEXT,
              gis_appeal_date TEXT, gis_appeal_status TEXT, status TEXT, finished_at INTEGER
            );
            INSERT INTO incidents VALUES
              (21, 'Черновик', 'guid', '2026-01-01T09:00:00Z', 'В работе', 'resolved', 1768122000);
          ''');
          },
        ),
      );
      addTearDown(db.close);
      final repo = SyncRepository(db);
      final before = (await repo.watchIncidentById(21).first)!;
      expect(before.gisAnswerNotRequired, isFalse);
      expect(before.gisAnswerText, 'Черновик');
      expect(before.gisReplyDeadline?.toUtc(), DateTime.utc(2026, 1, 11, 9));
      expect(before.needsGisReply, isTrue);
      expect(before.isDoneInJournal, isTrue);
      await repo.updateIncidentOffline(
        IncidentUpdate(id: 21, status: IncidentStatus.inProgress),
        resume: true,
      );
      final after = (await repo.watchIncidentById(21).first)!;
      expect(after.isDoneInJournal, isFalse);
      expect(after.needsGisReply, isTrue);
      expect(after.finishedAt, before.finishedAt);
      expect(after.gisReplyDeadline, before.gisReplyDeadline);
      expect(after.gisAnswerText, 'Черновик');
      expect(after.autoResolveOnFinish, isFalse);
    },
  );
}
