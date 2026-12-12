import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';

/// Проверяет схему локальной БД на in-memory sqlite.
///
/// Главное здесь — индексы. Раньше они объявлялись как
/// `@override List<Index> get indexes => [...]`, но у drift `Table` такого
/// геттера нет: код компилировался как обычный неиспользуемый метод, а индексы
/// в схему не попадали. Тест ловит повторение этой ошибки.
void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<Set<String>> indexNames() async {
    final rows = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
        .get();
    return rows.map((r) => r.read<String>('name')).toSet();
  }

  test('индекс по affected_houses.incident_id создан', () async {
    expect(await indexNames(), contains('affected_houses_incident_id'));
  });

  test('индекс по incident_photos.incident_id создан', () async {
    expect(await indexNames(), contains('incident_photos_incident_id'));
  });

  test('индексы зарегистрированы в схеме drift', () {
    final declared = db.allSchemaEntities.whereType<Index>().map((i) => i.entityName);
    expect(
      declared,
      containsAll(<String>[
        'affected_houses_incident_id',
        'incident_photos_incident_id',
      ]),
    );
  });

  test('индекс действительно используется планировщиком', () async {
    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN '
          'SELECT * FROM incident_photos WHERE incident_id = 1',
        )
        .get();
    final text = plan.map((r) => r.data.values.join(' ')).join('\n');
    expect(
      text,
      contains('incident_photos_incident_id'),
      reason: 'план запроса должен использовать индекс, а не сканировать таблицу:\n$text',
    );
  });

  test('схема применяется целиком и все таблицы создаются', () async {
    final rows = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
        .get();
    final tables = rows.map((r) => r.read<String>('name')).toSet();
    // Ключевые таблицы, на которых держится офлайн-кеш.
    expect(
      tables,
      containsAll(<String>[
        'incidents',
        'incident_photos',
        'affected_houses',
        'saved_locations',
        'pending_changes',
        'boiler_equipment_units_local',
        'equipment_components_local',
        'equipment_change_logs_local',
        'equipment_documents_local',
        'boiler_telemetry_latest_local',
      ]),
    );
  });

  test('инкрементальная миграция Drift v28 → v29 сохраняет кэш и добавляет таблицы оборудования', () async {
    // Эмулируем существующую БД версии 28 со старыми данными пользователя.
    final v28Db = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (rawDb) {
          rawDb.execute('PRAGMA user_version = 28;');
          rawDb.execute('''
            CREATE TABLE saved_locations (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              backend_id INTEGER,
              name TEXT,
              latitude REAL,
              longitude REAL
            );
          ''');
          rawDb.execute('''
            CREATE TABLE incidents (
              backend_id INTEGER PRIMARY KEY,
              type TEXT,
              status TEXT,
              local_pending_ack INTEGER NOT NULL DEFAULT 0
            );
          ''');
          rawDb.execute('''
            CREATE TABLE pending_changes (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              entity_type TEXT NOT NULL,
              action_type TEXT NOT NULL,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              created_at INTEGER NOT NULL DEFAULT 0
            );
          ''');
          rawDb.execute('''
            CREATE TABLE offline_outbox (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              idempotency_key TEXT NOT NULL UNIQUE,
              scope TEXT NOT NULL DEFAULT '',
              status TEXT NOT NULL DEFAULT 'pending',
              created_at INTEGER NOT NULL DEFAULT 0
            );
          ''');
          rawDb.execute(
            "INSERT INTO incidents (backend_id, type, status) VALUES (777, 'Сохранившийся инцидент v28', 'open');",
          );
          rawDb.execute(
            "INSERT INTO pending_changes (entity_type, action_type) VALUES ('incident', 'update');",
          );
        },
      ),
    );
    try {
      // Триггерим миграцию чтением
      final tables = (await v28Db
              .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
              .get())
          .map((r) => r.read<String>('name'))
          .toSet();
      expect(
        tables,
        containsAll(<String>[
          'boiler_equipment_units_local',
          'equipment_components_local',
          'equipment_change_logs_local',
          'equipment_documents_local',
          'boiler_telemetry_latest_local',
        ]),
      );

      // Проверяем новые колонки в incidents (v29 + v30)
      final cols = (await v28Db.customSelect('PRAGMA table_info(incidents)').get())
          .map((r) => r.read<String>('name'))
          .toSet();
      expect(
        cols,
        containsAll(<String>[
          'equipment_unit_id',
          'boiler_stopped',
          'power_loss_percent',
          'power_loss_mw',
          'power_loss_gcal_h',
          'boiler_operating_mode',
          'root_cause_summary',
          'equipment_unit_json',
          'equipment_unit_impacts_json',
          'equipment_defects_json',
        ]),
      );

      // Проверяем сохранность данных пользователя и очереди
      final incRows = await v28Db
          .customSelect('SELECT backend_id, type FROM incidents WHERE backend_id = 777')
          .get();
      expect(incRows.length, 1);
      expect(incRows.first.read<String>('type'), 'Сохранившийся инцидент v28');

      final pendingRows = await v28Db.customSelect('SELECT COUNT(*) AS cnt FROM pending_changes').get();
      expect(pendingRows.first.read<int>('cnt'), 1);
    } finally {
      await v28Db.close();
    }
  });

  test('Incidents accepts nullable boilerHouseId for UK/house-only incidents', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.into(db.incidents).insert(
          IncidentsCompanion.insert(
            backendId: const Value(9901),
            boilerHouseId: const Value(null),
            type: const Value('Уборка подъезда №2'),
            status: const Value('open'),
          ),
        );

    final row = await (db.select(db.incidents)
          ..where((t) => t.backendId.equals(9901)))
        .getSingle();
    expect(row.boilerHouseId == null, isTrue);
    expect(row.type, 'Уборка подъезда №2');
  });
}
