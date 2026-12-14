import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/equipment_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/equipment_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/widgets/equipment/equipment_unit_detail_sheet.dart';

import 'offline/fake_adapter.dart';

class _Write extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot(
    permissions: {'equipment.read': true, 'equipment.write': true},
    isLoaded: true,
  );
}

const _unitVersion = '2026-12-14T01:00:01.000001Z';
const _documentVersion = '2026-12-14T01:00:01.000002Z';
const _componentVersion = '2026-12-14T01:00:01.000003Z';

const _doc = {
  'id': 8,
  'equipment_unit_id': 42,
  'boiler_house_id': 1,
  'url': 'https://test.local/schema.png',
  'updated_at': _documentVersion,
};

class _Conflict extends EquipmentService {
  _Conflict(super.dio, super.repo);

  final detail = EquipmentUnitDetailModel.fromJson({
    'unit': {
      'id': 42,
      'name': 'Котёл',
      'boiler_house_id': 1,
      'updated_at': _unitVersion,
    },
    'documents': [_doc],
  });
  int reloads = 0;

  @override
  Future<EquipmentUnitDetailModel> getUnitDetail(
    int unitId, {
    bool includeArchived = false,
    bool allowOfflineFallback = true,
  }) async {
    reloads++;
    return detail;
  }
}

void main() {
  test(
    'Версии PUT при установке и снятии пина и выборе схемы, поддержка старых моделей',
    () async {
      final adapter = FakeAdapter();
      adapter.on(
        'PUT',
        '/api/v1/equipment/components/5/schematic-pin',
        (_) => const FakeReply(200, {
          'id': 5,
          'slot_name': 'Узел',
          'updated_at': _componentVersion,
        }),
      );
      adapter.on(
        'PUT',
        '/api/v1/equipment/documents/8/set-primary',
        (_) => const FakeReply(200, _doc),
      );
      final dio = fakeDio(adapter);
      addTearDown(dio.close);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final service = EquipmentService(dio, SyncRepository(db));
      final comp = await service.updateSchematicPin(
        5,
        schematicDocumentId: 8,
        schematicX: 0.25,
        schematicY: 0.5,
        ifUnmodifiedSince: _componentVersion,
      );
      await service.updateSchematicPin(5, ifUnmodifiedSince: comp.updatedAt);
      final primary = await service.setPrimarySchematic(
        8,
        ifUnmodifiedSince: _unitVersion,
      );
      expect(primary.updatedAt, _documentVersion);
      await service.updateSchematicPin(5);
      await service.setPrimarySchematic(8);
      expect(adapter.requests.map((r) => r.headers['If-Unmodified-Since']), [
        _componentVersion,
        _componentVersion,
        _unitVersion,
        null,
        null,
      ]);
      expect(adapter.requests[0].data['schematic_x'], 0.25);
      expect(adapter.requests[1].data['schematic_document_id'], isNull);
    },
  );

  testWidgets(
    'Выбор основной схемы отправляет версию агрегата, при 409 перечитывает карточку',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final adapter = FakeAdapter();
      adapter.on(
        'PUT',
        '/api/v1/equipment/documents/8/set-primary',
        (_) => const FakeReply(409, {'code': 'conflict'}),
      );
      final dio = fakeDio(adapter);
      addTearDown(dio.close);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final service = _Conflict(dio, SyncRepository(db));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            equipmentServiceProvider.overrideWithValue(service),
            permissionStateProvider.overrideWith(_Write.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: EquipmentUnitDetailSheet(
                unitId: 42,
                boilerHouseId: 1,
                initialDetail: service.detail,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Схема (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Сделать основной'));
      await tester.pumpAndSettle();
      expect(
        adapter.requests.single.headers['If-Unmodified-Since'],
        _unitVersion,
      );
      expect(service.reloads, 1);
      expect(
        find.textContaining('Другой пользователь изменил данные'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
