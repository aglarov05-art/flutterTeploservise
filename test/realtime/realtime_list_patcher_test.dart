import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/utils/realtime_list_patcher.dart';

class _Item {
  final int id;
  final String name;
  final bool active;
  const _Item(this.id, this.name, {this.active = true});
}

void main() {
  group('RealtimeListPatcher.apply', () {
    _Item fromJson(Map<String, dynamic> j) => _Item(
          j['id'] as int,
          j['name'] as String,
          active: j['active'] != false,
        );

    test('create prepends without duplicates and respects matchesFilter', () {
      const initial = [_Item(1, 'Alpha'), _Item(2, 'Beta')];

      final createEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'tariff',
        'action_type': 'create',
        'entity_id': '3',
        'entity_data': {'id': 3, 'name': 'Gamma', 'active': true},
      });
      final afterCreate = RealtimeListPatcher.apply<_Item>(
        initial,
        createEv,
        idOf: (e) => e.id,
        fromJson: fromJson,
        matchesFilter: (e) => e.active,
      );
      expect(afterCreate?.map((e) => e.id).toList(), [3, 1, 2]);

      // Filtered-out create leaves list unchanged
      final hiddenEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'tariff',
        'action_type': 'create',
        'entity_id': '4',
        'entity_data': {'id': 4, 'name': 'Hidden', 'active': false},
      });
      final afterHidden = RealtimeListPatcher.apply<_Item>(
        afterCreate!,
        hiddenEv,
        idOf: (e) => e.id,
        fromJson: fromJson,
        matchesFilter: (e) => e.active,
      );
      expect(afterHidden?.length, 3);
    });

    test('update patches in-place and removes item when it no longer passes filter', () {
      const initial = [_Item(1, 'Alpha'), _Item(2, 'Beta')];

      final updEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'tariff',
        'action_type': 'update',
        'entity_id': '2',
        'entity_data': {'id': 2, 'name': 'Beta Updated', 'active': true},
      });
      final patched = RealtimeListPatcher.apply<_Item>(
        initial,
        updEv,
        idOf: (e) => e.id,
        fromJson: fromJson,
        matchesFilter: (e) => e.active,
      );
      expect(patched?[1].name, 'Beta Updated');

      // Item stops matching filter -> removed
      final deactivateEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'tariff',
        'action_type': 'update',
        'entity_id': '2',
        'entity_data': {'id': 2, 'name': 'Beta Updated', 'active': false},
      });
      final afterExit = RealtimeListPatcher.apply<_Item>(
        patched!,
        deactivateEv,
        idOf: (e) => e.id,
        fromJson: fromJson,
        matchesFilter: (e) => e.active,
      );
      expect(afterExit?.map((e) => e.id).toList(), [1]);
    });

    test('delete removes item and reload returns null to trigger silent refetch', () {
      const initial = [_Item(1, 'Alpha'), _Item(2, 'Beta')];

      final delEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'tariff',
        'action_type': 'delete',
        'entity_id': '1',
      });
      final afterDel = RealtimeListPatcher.apply<_Item>(
        initial,
        delEv,
        idOf: (e) => e.id,
        fromJson: fromJson,
      );
      expect(afterDel?.map((e) => e.id).toList(), [2]);

      final reloadEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'tariff',
        'action_type': 'reload',
        'entity_id': '0',
      });
      final afterReload = RealtimeListPatcher.apply<_Item>(
        afterDel!,
        reloadEv,
        idOf: (e) => e.id,
        fromJson: fromJson,
      );
      expect(afterReload, isNull);
    });
  });

  group('RealtimeListPatcher.applyMaps', () {
    test('merges partial fields into existing map without wiping untouched keys', () {
      final initial = [
        {'id': 10, 'fio': 'Иванов', 'debt': 500.0, 'extra_ui_tag': 'vip'},
      ];

      final patchEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'account',
        'action_type': 'update',
        'entity_id': '10',
        'entity_data': {'id': 10, 'debt': 0.0},
      });

      final next = RealtimeListPatcher.applyMaps(initial, patchEv);
      expect(next, isNotNull);
      expect(next!.single['debt'], 0.0);
      expect(next.single['fio'], 'Иванов');
      expect(next.single['extra_ui_tag'], 'vip');
    });

    test('batchUpsert patches multiple items in-place in apply and applyMaps', () {
      final initialMaps = [
        {'id': 1, 'name': 'A', 'debt': 100.0},
        {'id': 2, 'name': 'B', 'debt': 200.0},
      ];
      final batchEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'account',
        'action_type': 'batch_upsert',
        'entity_id': '0',
        'entity_data': {
          'items': [
            {'id': 2, 'debt': 0.0},
            {'id': 3, 'name': 'C', 'debt': 50.0},
          ],
        },
      });

      final nextMaps = RealtimeListPatcher.applyMaps(
        initialMaps,
        batchEv,
        prependOnCreate: false,
      );
      expect(nextMaps, isNotNull);
      expect(nextMaps!.length, 3);
      expect(nextMaps[1]['name'], 'B');
      expect(nextMaps[1]['debt'], 0.0);
      expect(nextMaps[2]['id'], 3);
    });

    test('delete with affectedIds removes all matching rows and pruneSelection preserves surviving selection', () {
      final initial = [
        const _Item(1, 'A'),
        const _Item(2, 'B'),
        const _Item(3, 'C'),
      ];
      final delEv = RealtimeDomainEvent.fromActionMap({
        'entity_type': 'tariff',
        'action_type': 'delete',
        'entity_id': '0',
        'affected_ids': [1, 3],
      });
      final next = RealtimeListPatcher.apply<_Item>(
        initial,
        delEv,
        idOf: (e) => e.id,
        fromJson: (j) => _Item(j['id'] as int, j['name'] as String),
      );
      expect(next?.map((e) => e.id).toList(), [2]);

      final pruned = RealtimeListPatcher.pruneSelection<int, _Item>(
        {1, 2, 3},
        next!,
        (e) => e.id,
      );
      expect(pruned, {2});
    });
  });
}
