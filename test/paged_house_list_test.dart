import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/widgets/paged_house_list.dart';

class _LocationPages extends Fake implements LocationService {
  final calls = <(int?, int, int, String)>[];

  @override
  Future<List<SavedLocationResponse>> mapHousePage({
    HouseBuildingKind? houseKind,
    required int? boilerHouseId,
    bool assignedOnly = false,
    required String query,
    required int skip,
    required int afterId,
    required int limit,
  }) async {
    calls.add((boilerHouseId, skip, afterId, query));
    return List.generate(query.isEmpty ? limit : 1, (i) {
      final id = query.isEmpty ? afterId + i + 1 : 92715;
      return SavedLocationResponse(
        id: id,
        name: 'Дом $id',
        latitude: 0,
        longitude: 0,
        createdAt: '',
      );
    });
  }
}

void main() {
  testWidgets('Прокрутка и поиск по странице домов не загружают все адреса', (
    t,
  ) async {
    final service = _LocationPages();
    final query = ValueNotifier('');
    addTearDown(query.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [locationServiceProvider.overrideWithValue(service)],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<String>(
              valueListenable: query,
              builder: (_, q, _) => CustomScrollView(
                slivers: [
                  PagedHouseList(
                    boilerHouseId: 7,
                    query: q,
                    itemBuilder: (_, house) =>
                        ListTile(title: Text(house.name)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(service.calls, [(7, 0, 0, '')]);
    expect(find.text('Дом 1'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Дом 101'), 700);
    await t.pumpAndSettle();
    expect(service.calls.last, (7, 100, 100, ''));
    query.value = 'неполный';
    await t.pump();
    query.value = 'ФИАС';
    await t.pump();
    await t.pump(const Duration(milliseconds: 320));
    await t.pumpAndSettle();
    expect(service.calls, [
      (7, 0, 0, ''),
      (7, 100, 100, ''),
      (7, 0, 0, 'ФИАС'),
    ]);
    expect(find.text('Дом 92715'), findsOneWidget);
  });
}
