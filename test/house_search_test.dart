// Поиск домов внутри котельной.
//
// Раньше список домов выбранной котельной строился без учёта запроса:
// `filteredMapData` оставляет в `locations` ВСЕ дома найденной
// котельной (на карте так и нужно), и в списке это выглядело как
// неработающий поиск — что бы оператор ни набрал, список не менялся.
import 'package:flutter/material.dart';
import 'package:teploservice_flutter/models/location_directory.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/app_update_provider.dart';
import 'package:teploservice_flutter/providers/incident_providers.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/map_tile_provider.dart';
import 'package:teploservice_flutter/providers/pending_count_provider.dart';
import 'package:teploservice_flutter/providers/user_presence_provider.dart';
import 'package:teploservice_flutter/screens/map_screen.dart';
import 'package:teploservice_flutter/services/chat_read_service.dart';
import 'package:teploservice_flutter/services/incident_schedule_manager.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/sync_worker.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/utils/address_search_helper.dart';

class _FakeMapData extends MapData {
  final MapDataState _initial;
  _FakeMapData(this._initial);

  @override
  MapDataState build() => _initial;
}

class _NoopUnreadCounts extends UnreadCountsNotifier {
  @override
  Map<int, int> build() => const {};

  @override
  Future<void> fetchAll() async {}
}

class _NoopPermissionNotifier extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot();
}

class _NoopUsersPresence extends UsersNotifier {
  @override
  UsersState build() => UsersState();
}

class _NoopScheduleManager extends Fake implements IncidentScheduleManager {}

class _Uk extends CurrentOrganizationFunction {
  @override
  OrganizationFunction build() => OrganizationFunction.uk;
}

class _DirectoryPages extends Fake implements LocationService {
  final counts = <String?>[];
  final pages = <(int?, String)>[];
  final scopes = <int?>[];
  final types = <HouseBuildingKind?>[];
  int mkdCount = 2;

  @override
  Future<Map<HouseBuildingKind, int>> houseKindCounts({
    int? boilerHouseId,
    bool assignedOnly = false,
    bool unassignedOnly = false,
  }) async {
    scopes.add(boilerHouseId);
    return {
      if (mkdCount > 0) HouseBuildingKind.mkd: mkdCount,
      HouseBuildingKind.privateHouse: 92715 - mkdCount,
    };
  }

  @override
  Future<LocationDirectory?> directoryCounts({String? query, HouseBuildingKind? houseKind}) async {
    counts.add(query);
    return const LocationDirectory(1, {2573: 1});
  }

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
    pages.add((boilerHouseId, query));
    types.add(houseKind);
    return [
      SavedLocationResponse(
        id: 92715,
        name: 'Дом 92715',
        gisHouseKind: houseKind?.gisCode,
        latitude: 0,
        longitude: 0,
        createdAt: '',
      ),
    ];
  }
}

void main() {
  group('AddressSearchHelper.matchesHouse', () {
    test('пустой запрос подходит всем — показываем полный список', () {
      expect(
        AddressSearchHelper.matchesHouse('', name: 'ул. Айвазовского, д. 2А'),
        isTrue,
      );
      expect(
        AddressSearchHelper.matchesHouse('   ', name: 'ул. Перова, 29б'),
        isTrue,
      );
    });

    test('находит по части названия улицы', () {
      expect(
        AddressSearchHelper.matchesHouse(
          'айваз',
          name: 'ул. Айвазовского, д. 2А',
        ),
        isTrue,
      );
    });

    test('сокращения адреса не мешают: «Айвазовского 2» = «ул. …, д. 2А»', () {
      expect(
        AddressSearchHelper.matchesHouse(
          'Айвазовского 2',
          name: 'ул. Айвазовского, д. 2А',
        ),
        isTrue,
      );
    });

    test('порядок слов не важен', () {
      expect(
        AddressSearchHelper.matchesHouse(
          '29б Перова',
          name: 'ул. Перова, д. 29б',
        ),
        isTrue,
      );
    });

    test('чужой дом не находится', () {
      expect(
        AddressSearchHelper.matchesHouse(
          'Юсупова',
          name: 'ул. Айвазовского, д. 2А',
        ),
        isFalse,
      );
    });

    test('номер дома различает соседние адреса', () {
      // Именно на этом ломался старый поиск: в списке котельной
      // оставались оба дома.
      expect(
        AddressSearchHelper.matchesHouse(
          'Перова 297',
          name: 'пр-кт Али-Гаджи Акушинского, д. 299',
        ),
        isFalse,
      );
    });

    test('находит по управляющей компании', () {
      expect(
        AddressSearchHelper.matchesHouse(
          'теплосерв',
          name: 'ул. Айвазовского, д. 2А',
          managementCompany: 'УК Теплосервис',
        ),
        isTrue,
      );
    });

    test('находит по кадастровому номеру с двоеточиями', () {
      // Нормализация выбросила бы двоеточия, поэтому кадастровый
      // сверяется простой подстрокой.
      expect(
        AddressSearchHelper.matchesHouse(
          '05:40:000041:1718',
          name: 'ул. Айвазовского, д. 2А',
          cadastralNumber: '05:40:000041:1718',
        ),
        isTrue,
      );
      expect(
        AddressSearchHelper.matchesHouse(
          '000041:1718',
          name: 'ул. Айвазовского, д. 2А',
          cadastralNumber: '05:40:000041:1718',
        ),
        isTrue,
      );
    });

    test('регистр не важен', () {
      expect(
        AddressSearchHelper.matchesHouse(
          'АЙВАЗОВСКОГО',
          name: 'ул. айвазовского, д. 2А',
        ),
        isTrue,
      );
    });

    test('пустые УК и кадастровый не ломают поиск', () {
      expect(
        AddressSearchHelper.matchesHouse(
          'что-то',
          name: 'ул. Айвазовского, д. 2А',
          managementCompany: null,
          cadastralNumber: null,
        ),
        isFalse,
      );
    });

    test(
      'не вырезает буквы д/г/ул/пер внутри слов и снимает пр-кт и слитное д.19б',
      () {
        expect(
          AddressSearchHelper.normalize('Даганова, д.19б'),
          'даганова 19б',
        );
        expect(
          AddressSearchHelper.normalize('ул Даганова, д. 19А'),
          'даганова 19а',
        );
        expect(
          AddressSearchHelper.normalize('пр-кт Али-Гаджи Акушинского, д. 150А'),
          'али гаджи акушинского 150а',
        );
        expect(
          AddressSearchHelper.normalize('ул. Гагарина, д. 11а'),
          'гагарина 11а',
        );
        expect(AddressSearchHelper.normalize('ул. Булача, 5'), 'булача 5');
        expect(
          AddressSearchHelper.matchesHouse(
            'Акушинского 150А',
            name: 'пр-кт Али-Гаджи Акушинского, д. 150А',
          ),
          isTrue,
        );
        expect(
          AddressSearchHelper.matchesHouse(
            'Даганова 19б',
            name: 'Даганова, д.19б',
          ),
          isTrue,
        );
      },
    );
  });

  group('MapScreen: вход в котельную (кейс Даганова 19А, школа №40)', () {
    MapDataState buildTestMapState() {
      const now = '2026-10-07T23:34:17Z';
      final bhs = <BoilerHouseResponse>[
        for (int i = 1; i <= 35; i++)
          BoilerHouseResponse(
            id: 1000 + i,
            address: 'А-Котельная №${i.toString().padLeft(2, '0')}',
            latitude: 42.98,
            longitude: 47.45,
            siteNumber: '1',
            totalBoilersCount: 1,
            createdAt: now,
          ),
        BoilerHouseResponse(
          id: 2573,
          address: 'Даганова 19А, школа №40',
          latitude: 42.977198,
          longitude: 47.435221,
          siteNumber: '1',
          totalBoilersCount: 1,
          createdAt: now,
        ),
      ];
      final locs = <SavedLocationResponse>[
        SavedLocationResponse(
          id: 37378,
          gisHouseKind: 'MKD',
          name: 'пр-кт Али-Гаджи Акушинского, д. 150А',
          latitude: 42.976029,
          longitude: 47.43553,
          boilerHouseId: 2573,
          managementCompanyName: 'ООО УО "ЖЭУ №14"',
          cadastralNumber: '05:40:000041:150',
          floors: 9,
          residentsCount: 322,
          accountsCount: 142,
          createdAt: now,
        ),
        SavedLocationResponse(
          id: 37689,
          gisHouseKind: 'ZHD',
          name: 'ул Даганова, д. 19А',
          latitude: 42.976675,
          longitude: 47.435961,
          boilerHouseId: 2573,
          managementCompanyName: 'ЖСК "Транспортник"',
          floors: 10,
          createdAt: now,
        ),
        SavedLocationResponse(
          id: 38750,
          name: 'Даганова, д.19б',
          latitude: 42.976589,
          longitude: 47.434908,
          boilerHouseId: 2573,
          createdAt: now,
        ),
      ];
      return MapDataState(boilerHouses: bhs, locations: locs);
    }

    test(
      'filteredMapData находит дома по нечёткому адресу и кадастровому номеру',
      () {
        final state = buildTestMapState();
        final container = ProviderContainer(
          overrides: [mapDataProvider.overrideWith(() => _FakeMapData(state))],
        );
        addTearDown(container.dispose);

        container
            .read(mapSearchQueryProvider.notifier)
            .update('Акушинского 150А');
        var filtered = container.read(filteredMapDataProvider);
        expect(filtered.boilerHouses.map((b) => b.id), contains(2573));
        expect(filtered.locations.map((l) => l.id), contains(37378));

        container.read(mapSearchQueryProvider.notifier).update('Даганова 19б');
        filtered = container.read(filteredMapDataProvider);
        expect(filtered.boilerHouses.map((b) => b.id), contains(2573));
        expect(filtered.locations.map((l) => l.id), contains(38750));

        container
            .read(mapSearchQueryProvider.notifier)
            .update('05:40:000041:150');
        filtered = container.read(filteredMapDataProvider);
        expect(filtered.boilerHouses.map((b) => b.id), contains(2573));
        expect(filtered.locations.map((l) => l.id), contains(37378));
      },
    );

    test('УК применяет тип вместе с адресом и сохраняет исходный список', () {
      final state = buildTestMapState();
      final container = ProviderContainer(
        overrides: [
          mapDataProvider.overrideWith(() => _FakeMapData(state)),
          currentOrganizationFunctionProvider.overrideWith(_Uk.new),
        ],
      );
      addTearDown(container.dispose);
      final filter = container.read(mapFilterProvider.notifier);
      final search = container.read(mapSearchQueryProvider.notifier);
      Iterable<int> visible() => container.read(filteredMapDataProvider).locations.map((h) => h.id);
      search.update('Даганова');
      filter.setHouseKind(HouseBuildingKind.privateHouse);
      expect(visible(), [37689]);
      filter.setHouseKind(HouseBuildingKind.mkd);
      expect(visible(), isEmpty);
      filter.setHouseKind(HouseBuildingKind.unknown);
      expect(visible(), [38750]);
      filter.setHouseKind(null);
      expect(visible(), unorderedEquals([37689, 38750]));
      search.update('');
      expect(visible(), hasLength(3));
      expect(state.locations, hasLength(3));
    });

    testWidgets('Внутри котельной поиск загружает только страницу домов', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = _DirectoryPages();
      final state = MapDataState(
        boilerHouses: [buildTestMapState().boilerHouses.last],
        directory: const LocationDirectory(92715, {2573: 92715}),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // Поиск по локальному набору домов не требует сетевого подбора контуров.
            isOfflineProvider.overrideWithValue(true),
            locationServiceProvider.overrideWithValue(service),
            appUpdateVersionProvider.overrideWithValue(null),
            mapDataProvider.overrideWith(() => _FakeMapData(state)),
            allIncidentsProvider.overrideWith(
              (ref) => Stream.value(const <IncidentResponse>[]),
            ),
            unreadCountsProvider.overrideWith(_NoopUnreadCounts.new),
            permissionStateProvider.overrideWith(_NoopPermissionNotifier.new),
            usersWithPresenceProvider.overrideWith(_NoopUsersPresence.new),
            pendingCountsProvider.overrideWith(
              (ref) => Stream.value(const PendingCounts()),
            ),
            syncActivityProvider.overrideWith(
              (ref) => Stream.value(const SyncActivity(isSyncing: false)),
            ),
            incidentScheduleManagerProvider.overrideWithValue(
              _NoopScheduleManager(),
            ),
            resolvedMapTileSourceProvider.overrideWithValue(
              const MapTileConfig(
                urlTemplate: 'https://example.invalid/{z}/{x}/{y}.png',
              ),
            ),
          ],
          child: const MaterialApp(home: MapScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Домов: 92715'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'ФИАС');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(service.pages, [(2573, ''), (2573, 'фиас')]);
      expect(service.counts, isEmpty);
      expect(find.text('Дом 92715'), findsOneWidget);
      expect(find.text('Блок. застр.'), findsNothing);
      await tester.tap(find.text('МКД'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(service.pages.last, (2573, 'фиас'));
      expect(service.types.last, HouseBuildingKind.mkd);
      expect(find.text('Домов: 2'), findsOneWidget);
      expect(service.scopes, [2573]);
      expect(service.counts, isEmpty);

      final container = ProviderScope.containerOf(tester.element(find.byType(MapScreen)));
      Future<void> reclassify(int mkdCount) async {
        service.mkdCount = mkdCount;
        container.read(realtimeEventBusProvider).publish(
          RealtimeDomainEvent.fromActionMap({
            'action_type': 'update',
            'entity_type': 'saved_location',
            'entity_id': '92715',
          }),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
      }

      await reclassify(3);
      expect(find.text('Домов: 3'), findsOneWidget);
      await reclassify(0);
      expect(find.text('МКД'), findsNothing);
      expect(find.text('ИЖС'), findsNothing);
      expect(find.text('Домов: 92715'), findsOneWidget);
      expect(container.read(mapFilterProvider).houseKind, isNull);
      expect(service.types.last, isNull);
      expect(service.pages.last, (2573, 'фиас'));
      expect(service.counts, isEmpty);
      await tester.tap(find.byTooltip('К списку котельных'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'ФИАС');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(service.counts, ['фиас']);
      expect(find.text('Домов: 92715'), findsOneWidget);
    });
    testWidgets(
      'после поиска котельной «школа №40» и входа в неё видны все 3 дома, поиск внутри работает, а Назад возвращает прежний поиск',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final state = buildTestMapState();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              // Поиск по локальному набору домов не требует сетевого подбора контуров.
              isOfflineProvider.overrideWithValue(true),
              appUpdateVersionProvider.overrideWithValue(null),
              mapDataProvider.overrideWith(() => _FakeMapData(state)),
              allIncidentsProvider.overrideWith(
                (ref) => Stream.value(const <IncidentResponse>[]),
              ),
              unreadCountsProvider.overrideWith(_NoopUnreadCounts.new),
              permissionStateProvider.overrideWith(_NoopPermissionNotifier.new),
              usersWithPresenceProvider.overrideWith(_NoopUsersPresence.new),
              pendingCountsProvider.overrideWith(
                (ref) => Stream.value(const PendingCounts()),
              ),
              syncActivityProvider.overrideWith(
                (ref) => Stream.value(const SyncActivity(isSyncing: false)),
              ),
              incidentScheduleManagerProvider.overrideWithValue(
                _NoopScheduleManager(),
              ),
              resolvedMapTileSourceProvider.overrideWithValue(
                const MapTileConfig(
                  urlTemplate: 'https://example.invalid/{z}/{x}/{y}.png',
                ),
              ),
            ],
            child: const MaterialApp(home: MapScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Вводим поиск по названию котельной («школа №40»), которого нет в именах домов
        final searchField = find.byType(TextField).first;
        await tester.enterText(searchField, 'школа №40');
        await tester.pumpAndSettle();

        expect(find.text('Даганова 19А, школа №40'), findsOneWidget);
        expect(find.text('Домов: 3'), findsOneWidget);

        // 2. Заходим в котельную — все 3 дома обязаны отображаться, а не «Дома не найдены»
        await tester.tap(find.text('Даганова 19А, школа №40'));
        await tester.pumpAndSettle();

        expect(find.text('Дома не найдены'), findsNothing);
        expect(find.text('Домов: 3'), findsOneWidget);
        expect(
          find.text('пр-кт А. Акушинского, д. 150А'),
          findsOneWidget,
        );
        expect(find.text('ул. Даганова, д. 19А'), findsOneWidget);
        expect(find.text('Даганова, д.19б'), findsOneWidget);

        // 3. Поиск внутри котельной по нечёткому адресу дома работает и не ломает счётчик в шапке
        await tester.enterText(
          find.byType(TextField).first,
          'Акушинского 150А',
        );
        await tester.pumpAndSettle();
        expect(
          find.text('пр-кт А. Акушинского, д. 150А'),
          findsOneWidget,
        );
        expect(find.text('Даганова, д.19б'), findsNothing);
        expect(find.text('Домов: 3'), findsOneWidget);

        // 4. Кнопка «Назад» возвращает в список котельных с восстановленным поиском «школа №40»
        await tester.tap(find.byTooltip('К списку котельных'));
        await tester.pumpAndSettle();
        expect(find.text('Даганова 19А, школа №40'), findsOneWidget);
        final tf = tester.widget<TextField>(find.byType(TextField).first);
        expect(tf.controller?.text, 'школа №40');

        // 5. Очищаем поиск, скроллим список котельных вниз до «Даганова 19А, школа №40» и открываем
        await tester.tap(find.byTooltip('Очистить поиск'));
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('Даганова 19А, школа №40'),
          300,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Даганова 19А, школа №40'));
        await tester.pumpAndSettle();

        // После входа из глубины списка шторка прокручена к началу — все 3 дома видны
        expect(
          find.text('пр-кт А. Акушинского, д. 150А'),
          findsOneWidget,
        );
        expect(find.text('ул. Даганова, д. 19А'), findsOneWidget);
        expect(find.text('Даганова, д.19б'), findsOneWidget);
      },
    );
  });
}
