import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';

void main() {
  test(
    'Старый кэш: журнал упорядочен по регистрации, повторная загрузка снимает просрочку',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      const record = {
        'id': 42,
        'created_at': '2026-12-14T20:48:30Z',
        'status': 'resolved',
        'gis_appeal_guid': 'test-42',
        'gis_appeal_date': '2024-12-14T09:00:00Z',
        'gis_due_date': '18.12.2024',
        'gis_appeal_status': 'В работе',
        'gis_answer_at': '2024-12-15T10:00:00Z',
        'gis_answer_not_required': false,
      };
      await repo.upsertIncidents([
        IncidentResponse.fromJson(record),
        IncidentResponse(id: 22, createdAt: '2025-01-01T00:00:00Z'),
      ]);
      final journal = await repo.watchAllIncidents().first;
      expect(journal.map((i) => i.id), [22, 42]);
      final cached = (await repo.watchIncidentById(42).first)!;
      for (final field in record.keys.where((key) => key.startsWith('gis_'))) {
        expect(cached.toJson()[field], record[field], reason: field);
      }
      expect(cached.gisReplyDeadline?.toUtc(), DateTime.utc(2024, 12, 24, 9));
      expect(cached.gisReplyOverdueAt(DateTime.utc(2025)), isTrue);
      expect(journal.last.isDoneInJournal, isTrue);
      expect(cached.isDoneInJournal, isTrue);
      expect(cached.isGisCompletionConfirmed, isFalse);
      expect(cached.needsGisReply, isTrue);
      await repo.upsertIncidents([
        IncidentResponse.fromJson({
          ...record,
          'gis_appeal_status': 'Исполнено',
        }),
      ]);
      final confirmed = (await repo.watchIncidentById(42).first)!;
      expect(confirmed.isDoneInJournal, isTrue);
      expect(confirmed.isGisCompletionConfirmed, isTrue);
      expect(confirmed.isOverdue, isFalse);
      await repo.upsertIncidents([
        IncidentResponse.fromJson({...record, 'gis_answer_not_required': true}),
      ]);
      expect(
        (await repo.watchIncidentById(42).first)!.gisAnswerNotRequired,
        isTrue,
      );
    },
  );
}
