import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/utils/directory_search.dart';
import 'package:teploservice_flutter/utils/gis_registry.dart';
import 'package:teploservice_flutter/widgets/address_directory_row.dart';
import 'package:teploservice_flutter/widgets/house_detail/house_info_card.dart';

SavedLocationResponse _house(int id, String? kind) => SavedLocationResponse(
  id: id,
  name: 'Ленина, 5',
  latitude: 42,
  longitude: 48,
  floors: 1,
  gisHouseKind: kind,
  gisUniqueNumber: '05-0000$id',
  additionalData: const {
    'notes': 'Дом из базы Сбыта Махачкалатеплосервис',
    'building_kind': 'private',
    'building_height_m': 5,
    'gis_registry': {
      'premises_source': 'public',
      'premises_date': '2026-12-13',
    },
  },
  createdAt: '2026-12-21',
);

void main() {
  test('Не подменяем реальный ЛС, не придумываем номер, источник или дату', () {
    final old = AccountResponse.fromJson({
      'id': 11,
      'created_at': '2026-01-01',
      'account_number': null,
    });
    expect(old.premiseTitle, 'Помещение без номера');
    expect(old.registrySourceLabel, isNull);
    expect(old.notes, isNull);
    expect(old.toJson(), isNot(contains('notes')));
    expect(gisPremiseRowTitle({'id': 11, 'account_number': 'ACC-12'}), isNull);
    expect(gisRegistrySourceLabel('unknown', '2026-12-21'), isNull);
    expect(gisRegistrySourceLabel('public', '2026-02-31'), 'Открытый реестр ГИС ЖКХ');
  });

  test('Примечание сохраняется без номера ЛС и не подменяет источник ГИС', () {
    final unit = AccountResponse.fromJson({
      'id': 42,
      'created_at': '2026-01-01',
      'account_number': null,
      'notes': 'Помещение из базы Сбыта',
    });
    expect(AccountResponse.fromJson(unit.toJson()).notes, 'Помещение из базы Сбыта');
    expect(unit.registrySourceLabel, isNull);
  });
  test(
    'Тип берётся из реестра независимо от этажности и старого 3D-контура',
    () {
      for (final entry in {
        'MKD': 'МКД',
        'ZHD': 'ИЖС',
        'BLOCK': 'Дом блокированной застройки',
        null: 'Не определён',
        'other': 'Не определён',
      }.entries) {
        final loc = _house(5, entry.key);
        expect(resolveHouseBuildingKind(loc).label, entry.value);
        expect(
          SavedLocationResponse.fromJson(loc.toJson()).gisUniqueNumber,
          '05-00005',
        );
      }
      expect(
        AddressSearchQuery(
          '05-00003',
        ).houses([_house(2, 'ZHD'), _house(3, 'BLOCK')]).single.id,
        3,
      );
    },
  );

  test('Явный сброс типа переживает офлайн-очередь, пропуск не меняет тип', () {
    for (final patch in [
      <String, dynamic>{},
      {'gis_house_kind': null},
      {'gis_house_kind': 'BLOCK'},
      {'gis_house_kind': 'ZHD'},
      {'gis_house_kind': 'MKD'},
    ]) {
      final saved = SavedLocationUpdate.fromJson(patch).toJson();
      expect(saved, patch);
    }
    expect(SavedLocationUpdate(clearHouseKind: true).toJson(), {
      'gis_house_kind': null,
    });
    expect(
      SavedLocationCreate(
        name: 'дом',
        latitude: 42,
        longitude: 48,
        gisHouseKind: 'BLOCK',
      ).toJson()['gis_house_kind'],
      'BLOCK',
    );
  });

  test(
    'Два дома с одним адресом различаются по номеру ГИС в Drift, на карте, в поиске и карточке',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      final offline = OfflineCacheStore(db, organizationId: 7);
      await repo.upsertSavedLocations([_house(2, 'ZHD'), _house(3, 'BLOCK')]);
      // После обновления v38 номер ещё не известен, остальная карточка сохранена.
      await db.customStatement(
        'UPDATE saved_locations SET gis_unique_number = NULL WHERE backend_id=3',
      );
      await repo.fillMissingRegistryNumbers([
        _house(3, 'ZHD'),
        _house(4, 'MKD'),
        SavedLocationResponse.fromJson({
          ..._house(2, 'MKD').toJson(),
          'gis_unique_number': 'другое значение',
        }),
      ]);
      final saved = await repo.watchAllLocations().first;
      expect(
        saved.map(houseRegistryLabel),
        unorderedEquals([
          'ИЖС · ГИС № 05-00002',
          'Дом блокированной застройки · ГИС № 05-00003',
        ]),
      );
      final entries = await offline.locationResponse({
        'q': '05-00003',
        'off_balance': 'all',
        'directory': 'true',
      });
      expect((entries as List).single['gis_unique_number'], '05-00003');
      final detail = await offline.locationResponse(const {}, id: 3);
      expect(detail['gis_house_kind'], 'BLOCK');
      expect(detail['gis_unique_number'], '05-00003');
      expect(detail['additional_data']['building_height_m'], 5);
    },
  );

  testWidgets('Карточка показывает полный тип и номер ГИС на узком экране', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HouseInfoCard(location: _house(3, 'BLOCK')),
          ),
        ),
      ),
    );
    expect(
      find.text('Дом блокированной застройки · ГИС № 05-00003'),
      findsOneWidget,
    );
    expect(find.text('Помещения · Открытый реестр ГИС ЖКХ · 13.12.2026'), findsOneWidget);
    expect(find.text('Дом из базы Сбыта Махачкалатеплосервис'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('В справочнике адресов примечание показывается отдельно от адреса', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final result = showAddressDetails(context, _house(3, 'MKD'));
    await tester.pumpAndSettle();
    expect(find.text('Примечание'), findsOneWidget);
    expect(find.text('Дом из базы Сбыта Махачкалатеплосервис'), findsOneWidget);
    expect(find.text('Ленина, 5'), findsOneWidget);
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();
    expect(await result, isFalse);
  });
}
