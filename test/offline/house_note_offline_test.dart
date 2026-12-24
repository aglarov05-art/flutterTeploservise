import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';

void main() {
  late AppDatabase db;
  late SyncRepository repo;
  final original = SavedLocationResponse(
    id: 17,
    name: 'ул. Мира, д. 17',
    latitude: 42.98,
    longitude: 47.5,
    createdAt: '2025-01-01T00:00:00Z',
    updatedAt: '2025-03-01T00:00:00Z',
    additionalData: const {'notes': 'Старый текст', 'source': 'ГИС ЖКХ'},
  );

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    await repo.upsertSavedLocations([original]);
  });
  tearDown(() => db.close());

  Future<void> save(String note) {
    final payload = SavedLocationUpdate(
      additionalData: {...original.additionalData!, 'notes': note},
    ).toJson();
    return repo.saveLocationEditOffline(
      local: SavedLocationResponse.fromJson({...original.toJson(), ...payload}),
      payload: payload,
      baseVersion: original.updatedAt,
    );
  }

  Future<Map<String, dynamic>> localData() async {
    final row = await db.select(db.savedLocations).getSingle();
    return jsonDecode(row.additionalDataJson!) as Map<String, dynamic>;
  }

  test('Правка видна сразу и защищена от старого ответа сервера', () async {
    final version = repo.snapshotVersion('saved_location');
    const text = 'Подъезд 1\nКлюч у диспетчера';
    await save(text);
    expect(await localData(), {'notes': text, 'source': 'ГИС ЖКХ'});
    expect(repo.snapshotVersion('saved_location'), isNot(version));
    await repo.upsertSavedLocations([original]);
    expect((await localData())['notes'], text);
    final queued = (await repo.getPendingChanges()).single;
    expect(queued.entityType, 'saved_location');
    expect(queued.entityId, original.id);
    expect(queued.actionType, 'update');
    final payload = SyncRepository.decodePayload(queued);
    expect(payload[SyncRepository.baseVersionField], original.updatedAt);
    expect(payload['additional_data'], await localData());
  });

  test('Очистка сохраняет пустую строку в карточке и очереди', () async {
    await save('');
    await repo.upsertSavedLocations([original]);
    const expected = {'notes': '', 'source': 'ГИС ЖКХ'};
    expect(await localData(), expected);
    final queued = (await repo.getPendingChanges()).single;
    expect(SyncRepository.decodePayload(queued)['additional_data'], expected);
  });

  test('Старая форма с пустым списком фото не удаляет снимки дома', () async {
    final withPhoto = SavedLocationResponse.fromJson({
      ...original.toJson(),
      'photos': [
        {'id': 42, 'url': 'photo.jpg'},
      ],
    });
    await repo.upsertSavedLocations([withPhoto]);
    final payload = SavedLocationUpdate(
      additionalData: {...original.additionalData!, 'notes': 'Правка'},
    ).toJson();
    await repo.saveLocationEditOffline(
      local: SavedLocationResponse.fromJson({
        ...original.toJson(),
        ...payload,
        'photos': [],
      }),
      payload: payload,
      baseVersion: original.updatedAt,
    );
    expect((await db.select(db.housePhotos).getSingle()).backendId, 42);
  });

  test('При ошибке записи дома задание на отправку откатывается', () async {
    await db.customStatement('''
      CREATE TRIGGER reject_edit BEFORE UPDATE ON saved_locations
      BEGIN SELECT RAISE(ABORT, 'reject_edit'); END
    ''');
    await expectLater(
      save('Новый текст'),
      throwsA(predicate((error) => error.toString().contains('reject_edit'))),
    );
    expect(await repo.getPendingChanges(), isEmpty);
    expect(await localData(), original.additionalData);
  });
}
