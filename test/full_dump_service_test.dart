import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/services/full_dump_platform_native.dart';
import 'package:teploservice_flutter/services/full_dump_service.dart';

void main() {
  test(
    '100% локальный дамп SQLite через VACUUM INTO захватывает все таблицы (включая новые) и восстанавливается в пустую БД',
    () async {
      final workDir = await Directory.systemTemp.createTemp('teplo_flutter_dump_test_');
      addTearDown(() async {
        if (await workDir.exists()) {
          await workDir.delete(recursive: true);
        }
      });

      final srcDbFile = File(p.join(workDir.path, 'source.sqlite'));
      final db = AppDatabase.forTesting(NativeDatabase(srcDbFile));
      final String restoredPath;
      try {
        // Заполняем ключевые таблицы приложения: котельные, дома с координатами и тех. характеристиками,
        // инциденты, лицевые счета, платёжные документы.
        await db.customStatement(
          "INSERT INTO boiler_houses (backend_id, name, latitude, longitude, total_boilers_count) "
          "VALUES (1, 'Котельная №1', 42.98, 47.50, 4)",
        );
        await db.customStatement(
          "INSERT INTO saved_locations (backend_id, name, latitude, longitude, floors, total_area, cadastral_number, boiler_house_id) "
          "VALUES (10, 'ул. Ленина, 10', 42.9849, 47.5047, 5, 3420.5, '05:40:000001:12', 1)",
        );
        await db.customStatement(
          "INSERT INTO incidents (backend_id, type, status, boiler_house_id) "
          "VALUES (100, 'Порыв трассы', 'open', 1)",
        );
        await db.into(db.myAccounts).insert(
          MyAccountsCompanion.insert(
            locationUUID: 'loc-uuid-10',
            accountNumber: const Value('4070281001'),
            fio: const Value('Иванов И.И.'),
            backendId: const Value(200),
            locationId: const Value(10),
          ),
        );
        await db.customStatement(
          "INSERT INTO payment_documents_local (backend_id, account_id, period_date, total_charged) "
          "VALUES (300, 200, '2026-11-01', 2450.80)",
        );

        // Динамически создаём НОВУЮ таблицу, которой НЕТ в @DriftDatabase —
        // доказываем, что дамп не хардкодит список таблиц/моделей!
        await db.customStatement(
          'CREATE TABLE future_custom_telemetry (id INTEGER PRIMARY KEY, code TEXT NOT NULL, val REAL)',
        );
        await db.customStatement(
          "INSERT INTO future_custom_telemetry VALUES (1, 'T1', 79.5), (2, 'T2', 82.0)",
        );

        // Создаём тестовый локальный медиафайл
        final mediaDir = Directory(p.join(workDir.path, 'local_photos'));
        await mediaDir.create(recursive: true);
        await File(p.join(mediaDir.path, 'inc_100.jpg')).writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0]);

        final pkg = await createVerifiedLocalDumpZip(
          db,
          workRootDir: workDir,
          extraMediaDirs: [mediaDir],
        );

        expect(pkg.manifest['dialect'], 'sqlite');
        expect((pkg.manifest['verification'] as Map)['verified'], isTrue);
        final tablesMap = (pkg.manifest['tables'] as Map).cast<String, dynamic>();
        // Все 18 таблиц схемы + новая динамическая таблица future_custom_telemetry
        expect(tablesMap.length, greaterThanOrEqualTo(19));
        expect(tablesMap['future_custom_telemetry'], 2);
        expect(tablesMap['saved_locations'], 1);
        expect(tablesMap['boiler_houses'], 1);
        expect(tablesMap['incidents'], 1);
        expect(tablesMap['my_accounts'], 1);
        expect(tablesMap['payment_documents_local'], 1);
        expect((pkg.manifest['media'] as Map)['files_count'], 1);

        // Восстанавливаем ZIP в пустую папку и проверяем 100% совпадение таблиц и строк
        final restoreDir = Directory(p.join(workDir.path, 'empty_restore_target'));
        final report = await restoreAndVerifyLocalDumpZip(
          zipFile: pkg.zipFile,
          targetDir: restoreDir,
        );
        expect((report['verification'] as Map)['verified'], isTrue);
        expect(report['restored_media_count'], 1);

        restoredPath = report['restored_db_path'] as String;
      } finally {
        await db.close();
      }

      // Повторное открытие восстановленного файла после завершения проверки.
      final restoredDb = AppDatabase.forTesting(NativeDatabase(File(restoredPath)));
      addTearDown(restoredDb.close);
      final loc = await restoredDb
          .customSelect('SELECT latitude, longitude, cadastral_number FROM saved_locations WHERE backend_id = 10')
          .getSingle();
      expect(loc.read<double>('latitude'), closeTo(42.9849, 0.0001));
      expect(loc.read<double>('longitude'), closeTo(47.5047, 0.0001));
      expect(loc.read<String>('cadastral_number'), '05:40:000001:12');

      final futureCnt = await restoredDb
          .customSelect('SELECT COUNT(*) AS cnt FROM future_custom_telemetry')
          .getSingle();
      expect(futureCnt.read<int>('cnt'), 2);
    },
  );

  test('Проверка старого дампа не меняет файл и обнаруживает расхождения с манифестом', () async {
    final root = await Directory.systemTemp.createTemp('teplo_dump_legacy_');
    addTearDown(() => root.delete(recursive: true));
    final file = File(p.join(root.path, 'legacy.sqlite'));
    final db = AppDatabase.forTesting(NativeDatabase(file, enableMigrations: false));
    try {
      await db.customStatement('CREATE TABLE legacy_only (id INTEGER PRIMARY KEY)');
      await db.customStatement('INSERT INTO legacy_only VALUES (7)');
      await db.customStatement('PRAGMA user_version = 28');
    } finally {
      await db.close();
    }
    final original = await file.readAsBytes();
    final verified = await verifySqliteDumpFile(
      dumpFile: file,
      expectedTableCounts: {'legacy_only': 1},
    );
    expect(verified['integrity_check'], 'ok');
    for (final invalid in [<String, int>{}, {'legacy_only': 2}, {'missing': 0}]) {
      await expectLater(
        verifySqliteDumpFile(dumpFile: file, expectedTableCounts: invalid),
        throwsA(isA<LocalDumpVerificationException>()),
      );
    }
    expect(await file.readAsBytes(), orderedEquals(original));
  });

  test(
    'Автопроверка полноты падает с LocalDumpVerificationException при пропущенной таблице или расхождении COUNT(*)',
    () async {
      final workDir = await Directory.systemTemp.createTemp('teplo_flutter_dump_fail_');
      addTearDown(() async {
        if (await workDir.exists()) {
          await workDir.delete(recursive: true);
        }
      });

      final dbFile = File(p.join(workDir.path, 'partial.sqlite'));
      final db = AppDatabase.forTesting(NativeDatabase(dbFile));
      await db.customStatement("INSERT INTO boiler_houses (backend_id, name) VALUES (1, 'К1')");
      await db.close();

      await expectLater(
        verifySqliteDumpFile(
          dumpFile: dbFile,
          expectedTableCounts: {'boiler_houses': 1, 'non_existent_table': 0},
        ),
        throwsA(isA<LocalDumpVerificationException>()),
      );

      await expectLater(
        verifySqliteDumpFile(
          dumpFile: dbFile,
          expectedTableCounts: {'boiler_houses': 999},
        ),
        throwsA(isA<LocalDumpVerificationException>()),
      );
    },
  );

  test('FullDumpManifestPreview корректно парсит ответ /backups/full-dump/manifest', () {
    final preview = FullDumpManifestPreview.fromJson({
      'dialect': 'postgresql',
      'tables_count': 42,
      'total_rows': 18540,
      'alembic_revisions': ['20261120_init'],
      'tables': {'public.saved_locations': 320, 'public.incidents': 918},
      'media': {
        'files_count': 140,
        'total_bytes': 15728640,
        'roots': ['private_docs', 'uploads'],
      },
    });
    expect(preview.dialect, 'postgresql');
    expect(preview.tablesCount, 42);
    expect(preview.totalRows, 18540);
    expect(preview.mediaFilesCount, 140);
    expect(preview.mediaSizeLabel, '15.0 МБ');
  });
}
