import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/address_book_screen.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';

import 'offline/fake_adapter.dart';

class _LocalHouses extends Fake implements SyncRepository {
  final removed = <int>[];

  @override
  Future<void> deleteSavedLocation(int backendId) async =>
      removed.add(backendId);
}

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() =>
      const PermissionSnapshot(isLoaded: true, permissions: {});
}

class _Locations extends Fake implements LocationService {
  final calls = <(List<int>, bool)>[];
  bool failFirst = false;
  bool failSecond = false;
  bool secondSucceeded = false;
  Map<String, dynamic>? first;
  int loads = 0;

  @override
  Future<List<SavedLocationResponse>> searchHouses({
    HouseBuildingKind? houseKind,
    int skip = 0,
    int limit = 20,
    String? q,
    bool unassignedOnly = false,
    HouseDirectorySort? sort,
  }) async {
    loads++;
    return [
      for (final id in [1, 2, 3])
        if (calls.isEmpty || id != 1)
          SavedLocationResponse(
            id: id,
            name: 'Мира, $id',
            latitude: 0,
            longitude: 0,
            createdAt: '2026-01-01',
            canDelete: id != 2,
            accountsCount: id == 2 ? 7 : 0,
          ),
    ];
  }

  @override
  Future<Map<String, dynamic>> bulkDeleteLocations(
    List<int> ids, {
    bool force = false,
  }) async {
    calls.add((ids, force));
    if (!force) {
      if (failFirst) throw Exception('Нет связи');
      if (first != null) return first!;
      return {
        'deleted': 1,
        'skipped': [
          {
            'id': 2,
            'name': 'Мира, 2',
            'reason': 'лицевых счетов: 7, документов: 3',
          },
        ],
        'errors': [
          {'id': 3, 'name': 'Мира, 3', 'error': 'Дом занят'},
        ],
      };
    }
    if (failSecond) throw Exception('Нет связи');
    if (secondSucceeded) return {'deleted': 1, 'skipped': [], 'errors': []};
    return {
      'deleted': 0,
      'skipped': [],
      'errors': [
        {'id': 2, 'name': 'Мира, 2', 'error': 'Связанные записи'},
      ],
    };
  }
}

Future<_Locations> _open(WidgetTester t) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.reset);
  final svc = _Locations();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        locationServiceProvider.overrideWithValue(svc),
        permissionStateProvider.overrideWith(_Permissions.new),
      ],
      child: const MaterialApp(home: AddressBookScreen()),
    ),
  );
  await t.pumpAndSettle();
  await t.longPress(find.text('Мира, 1'));
  await t.pumpAndSettle();
  for (final id in [2, 3]) {
    await t.tap(find.text('Мира, $id'));
    await t.pumpAndSettle();
  }
  await t.tap(find.byTooltip('Удалить выбранные'));
  await t.pumpAndSettle();
  return svc;
}

Future<void> _press(WidgetTester t, String label) async {
  await t.tap(find.text(label));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  test('Кэш удаляет лишь однозначно подтверждённые сервером дома', () async {
    final api = FakeAdapter();
    final dio = fakeDio(api);
    addTearDown(dio.close);
    final cache = _LocalHouses();
    final service = LocationService(dio, cache);
    Future<void> run(int count, List<int> skipped) async {
      api.on(
        'POST',
        '/api/v1/locations/bulk-delete',
        (_) => FakeReply(200, {
          'deleted': count,
          'skipped': [
            for (final id in skipped) {'id': id},
          ],
          'errors': [
            {'id': 3},
          ],
        }),
      );
      await service.bulkDeleteLocations([1, 2, 3]);
    }

    await run(1, []);
    await run(2, [99]);
    await run(1, [2, 2]);
    expect(cache.removed, isEmpty);
    await run(1, [2]);
    expect(cache.removed, [1]);
  });

  for (final refresh in [false, true]) {
    testWidgets(
      'Сбой первого удаления сохраняет выбор без повтора, сверка $refresh',
      (t) async {
        final svc = await _open(t);
        svc.failFirst = true;
        await _press(t, 'Удалить без связей');
        expect(find.text('Результат удаления неизвестен'), findsOneWidget);
        expect(find.textContaining('Нет связи'), findsOneWidget);
        expect(find.textContaining('Exception:'), findsNothing);
        expect(
          find.textContaining('Нет подтверждения по адресам (3)'),
          findsOneWidget,
        );
        expect(find.textContaining('сверьте выбор'), findsOneWidget);
        expect(find.textContaining('Удалено'), findsNothing);
        expect(svc.loads, 1);
        await _press(t, refresh ? 'Обновить список' : 'Закрыть');
        // При сверке сервер возвращает только дома 2 и 3.
        expect(svc.loads, refresh ? 2 : 1);
        expect(
          find.text(refresh ? 'Выбрано: 2' : 'Выбрано: 3'),
          findsOneWidget,
        );
        expect(svc.calls, hasLength(1));
        expect(svc.calls.single.$2, isFalse);
      },
    );
  }
  testWidgets('Отмена после сверки адресов не запускает удаление', (t) async {
    final svc = await _open(t);
    t.view.physicalSize = const Size(320, 568);
    await t.pumpAndSettle();
    expect(find.text('Удалить без связей').hitTestable(), findsOneWidget);
    for (final id in [1, 2, 3]) {
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('Мира, $id'),
        ),
        findsOneWidget,
      );
    }
    expect(find.textContaining('лицевых счетов: 7'), findsOneWidget);
    await _press(t, 'Отмена');
    expect(svc.calls, isEmpty);
  });
  testWidgets('Посторонний адрес из ответа не попадает во второй запрос', (
    t,
  ) async {
    final svc = await _open(t);
    svc.first = {
      'deleted': 0,
      'skipped': [
        {'id': 99, 'name': 'Чужой адрес'},
      ],
    };
    await _press(t, 'Удалить без связей');
    expect(svc.calls, hasLength(1));
    expect(find.text('Удалить 1'), findsNothing);
    expect(find.textContaining('Нет подтверждения'), findsOneWidget);
  });
  testWidgets('Количество без подтверждения не приписывается к удалённым', (
    t,
  ) async {
    final svc = await _open(t);
    svc.first = {'deleted': 2, 'skipped': [], 'errors': []};
    await _press(t, 'Удалить без связей');
    for (final id in [1, 2, 3]) {
      expect(find.textContaining('Мира, $id (№ $id)'), findsOneWidget);
    }
    expect(find.textContaining('Удалено 2 из 3'), findsOneWidget);
    expect(
      find.textContaining('Нет подтверждения по адресам (1)'),
      findsOneWidget,
    );
  });
  testWidgets('Успех первой операции не требует второго подтверждения', (
    t,
  ) async {
    final svc = await _open(t);
    svc.first = {'deleted': 3, 'skipped': [], 'errors': []};
    await _press(t, 'Удалить без связей');
    expect(svc.calls, hasLength(1));
    expect(find.text('Удалено 3 из 3'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });
  testWidgets('Успех второго шага не скрывает ошибку первого', (t) async {
    final svc = await _open(t);
    svc.secondSucceeded = true;
    await _press(t, 'Удалить без связей');
    await _press(t, 'Удалить 1');
    expect(find.textContaining('Удалено 2 из 3'), findsOneWidget);
    expect(find.textContaining('Мира, 3 — Дом занят'), findsOneWidget);
    expect(find.textContaining('Пропущено'), findsNothing);
    expect(svc.calls.last.$1, [2]);
  });
  for (final action in ['Оставить', 'Подтвердить', 'Сбой']) {
    testWidgets('Частичный итог двух этапов — $action', (t) async {
      final svc = await _open(t);
      await _press(t, 'Удалить без связей');
      expect(svc.calls.single.$1, [1, 2, 3]);
      expect(svc.calls.single.$2, isFalse);
      expect(
        find.textContaining('Мира, 2 — лицевых счетов: 7, документов: 3'),
        findsOneWidget,
      );
      expect(find.textContaining('Мира, 3 — Дом занят'), findsOneWidget);
      svc.failSecond = action == 'Сбой';
      await _press(t, action == 'Оставить' ? 'Оставить' : 'Удалить 1');
      expect(svc.loads, 2);
      expect(find.textContaining('Удалено 1 из 3'), findsOneWidget);
      expect(find.textContaining('Мира, 3 — Дом занят'), findsOneWidget);
      if (action == 'Оставить') {
        expect(svc.calls, hasLength(1));
        expect(find.textContaining('Пропущено 1'), findsOneWidget);
      } else {
        expect(svc.calls, hasLength(2));
        expect(svc.calls.last.$1, [2]);
        expect(svc.calls.last.$2, isTrue);
        expect(
          find.textContaining(
            action == 'Сбой' ? 'Нет связи' : 'Мира, 2 — Связанные записи',
          ),
          findsOneWidget,
        );
      }
    });
  }
}
