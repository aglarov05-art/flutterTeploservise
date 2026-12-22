import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/screens/address_book_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/offline_cache_store.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/widgets/house_kind_filter.dart';
import 'package:teploservice_flutter/widgets/house_type_illustration.dart';
import 'package:teploservice_flutter/widgets/house_selection_dialog.dart';

typedef _Kind = HouseBuildingKind;

SavedLocationResponse _house(int id, _Kind kind) => SavedLocationResponse(
  id: id,
  name: 'Мира, $id',
  latitude: 0,
  longitude: 0,
  createdAt: '2026-01-01',
  gisHouseKind: kind.gisCode,
);

class _UK extends CurrentOrganizationFunction {
  @override
  OrganizationFunction build() => OrganizationFunction.uk;
}

class _Permissions extends PermissionStateNotifier {
  _Permissions(this.canUpdate);
  final bool canUpdate;

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {PermissionKey.savedLocationUpdate: canUpdate},
  );
}

class _Locations extends Fake implements LocationService {
  final scopes = <(int?, bool, bool)>[];
  final calls = <(_Kind?, String?, int, bool)>[];
  Set<_Kind> kinds = _Kind.values.toSet();
  Completer<List<SavedLocationResponse>>? pending;
  bool offline = false;
  final sorts = <HouseDirectorySort?>[];
  List<SavedLocationResponse>? rows;
  int? matches;
  final countQueries = <(String?, _Kind?)>[];

  @override
  Future<int> countSavedLocations({
    bool useCache = true,
    _Kind? houseKind,
    String? query,
  }) async {
    countQueries.add((query, houseKind));
    return matches ?? 0;
  }

  @override
  Future<Map<_Kind, int>> houseKindCounts({
    int? boilerHouseId,
    bool assignedOnly = false,
    bool unassignedOnly = false,
  }) async {
    scopes.add((boilerHouseId, assignedOnly, unassignedOnly));
    return {for (final k in kinds) k: 1};
  }

  @override
  Future<List<SavedLocationResponse>> searchHouses({
    int skip = 0,
    int limit = 20,
    String? q,
    bool unassignedOnly = false,
    _Kind? houseKind,
    HouseDirectorySort? sort,
  }) async {
    calls.add((houseKind, q, skip, unassignedOnly));
    sorts.add(sort);
    if (rows case final items?) return items;
    if (offline) {
      throw DioException(
        requestOptions: RequestOptions(path: '/locations/'),
        type: DioExceptionType.connectionError,
      );
    }
    if (pending case final delayed?) {
      pending = null;
      return delayed.future;
    }
    if (q == 'Нет') return [];
    if (houseKind == null && q == null) {
      // The first page may include only one kind while others exist later.
      return List.generate(
        skip == 0 ? limit : 1,
        (i) => _house(skip + i + 1, _Kind.mkd),
      );
    }
    return [_house(201 + (houseKind?.index ?? 0), houseKind ?? _Kind.mkd)];
  }

  @override
  Future<List<SavedLocationResponse>> mapHousePage({
    required int? boilerHouseId,
    bool assignedOnly = false,
    required String query,
    required int skip,
    required int afterId,
    required int limit,
    _Kind? houseKind,
  }) async {
    expect(boilerHouseId, 17);
    expect(assignedOnly, isTrue);
    expect(afterId, 0);
    calls.add((houseKind, query, skip, false));
    return [_house(300, houseKind ?? _Kind.mkd)];
  }
}

class _Offline extends Fake implements OfflineCacheStore {
  final queries = <Map<String, String>>[];

  @override
  Future<dynamic> locationResponse(
    Map<String, String> query, {
    bool count = false,
    int? id,
  }) async {
    queries.add(query);
    return [_house(10, _Kind.fromGis(query['gis_house_kind'])).toJson()];
  }
}

Future<void> _open(
  WidgetTester t,
  _Locations service,
  Widget child, {
  _Offline? cache,
  bool canUpdate = false,
  Dio? dio,
  Size size = const Size(650, 800),
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        if (dio != null) ...[
          dioProvider.overrideWithValue(dio),
          usersProvider.overrideWithValue(const AsyncData([])),
        ],
        isOfflineProvider.overrideWithValue(cache != null),
        locationServiceProvider.overrideWithValue(service),
        permissionStateProvider.overrideWith(() => _Permissions(canUpdate)),
        if (cache != null) offlineCacheStoreProvider.overrideWithValue(cache),
        if (child is AddressBookScreen)
          currentOrganizationFunctionProvider.overrideWith(_UK.new),
      ],
      child: MaterialApp(home: child),
    ),
  );
  await t.pumpAndSettle();
}

Finder _label(String text) => find.descendant(
  of: find.byType(HouseKindFilter),
  matching: find.text(text),
);

void main() {
  testWidgets('Прокрутка, счётчики и стрелки сохраняют доступ ко всем типам', (
    t,
  ) async {
    final service = _Locations()..rows = [_house(1, _Kind.mkd)];
    await _open(
      t,
      service,
      const AddressBookScreen(),
      size: const Size(390, 844),
    );
    expect(service.scopes, [(null, false, false)]);
    expect(_label('4'), findsOneWidget);
    expect(_label('1'), findsNWidgets(4));
    for (final label in ['Все', 'МКД', 'ИЖС', 'Блок. застр.', 'Без типа']) {
      final text = t.widget<Text>(_label(label));
      expect(text.style?.fontSize, 13.5);
      expect(text.style?.fontWeight, FontWeight.w600);
    }
    await t.drag(find.byType(HouseKindFilter), const Offset(-470, 0));
    await t.pumpAndSettle();
    await t.tap(_label('Без типа'));
    await t.pumpAndSettle();
    expect(service.calls.last.$1, _Kind.unknown);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(service.calls.last.$1, _Kind.block);
    await t.enterText(find.byType(TextField), 'Мира');
    await t.pumpAndSettle();
    expect(service.scopes, hasLength(1));
    expect(_label('4'), findsOneWidget);
    await t.tap(find.text('Сбросить'));
    await t.pumpAndSettle();
    expect(_label('Все').hitTestable(), findsOneWidget);
    expect(service.calls.last.$1, isNull);
  });

  for (final allowed in [true, false]) {
    testWidgets('«Указать тип» учитывает право изменения дома ($allowed)', (
      t,
    ) async {
      final service = _Locations()
        ..rows = [_house(1, _Kind.unknown), _house(2, _Kind.mkd)];
      await _open(t, service, const AddressBookScreen(), canUpdate: allowed);
      await t.tap(find.byTooltip('Действия с домом').first);
      await t.pumpAndSettle();
      expect(find.text('Указать тип'), allowed ? findsOneWidget : findsNothing);
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Действия с домом').last);
      await t.pumpAndSettle();
      expect(find.text('Указать тип'), findsNothing);
    });
  }

  testWidgets('«Указать тип» сразу открывает выбор без автоматической записи', (
    t,
  ) async {
    final service = _Locations()..rows = [_house(1, _Kind.unknown)];
    final requests = <String>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request.method);
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: request.path.contains('house-documents')
                    ? []
                    : <String, dynamic>{},
              ),
            );
          },
        ),
      );
    addTearDown(dio.close);
    await _open(
      t,
      service,
      const AddressBookScreen(),
      canUpdate: true,
      dio: dio,
    );
    await t.tap(find.byTooltip('Действия с домом'));
    await t.pumpAndSettle();
    await t.tap(find.text('Указать тип'));
    await t.pumpAndSettle();
    final option = find.widgetWithText(ListTile, 'ИЖС');
    expect(option, findsOneWidget);
    await t.tap(option);
    await t.pumpAndSettle();
    expect(option, findsNothing);
    expect(find.text('ИЖС'), findsWidgets);
    expect(requests, everyElement('GET'));
    expect(t.takeException(), isNull);
  });

  testWidgets('В списке пгт, в карточке и буфере обмена полный адрес', (
    t,
  ) async {
    const full =
        '367902, Республика Дагестан, городской округ город Махачкала, '
        'посёлок городского типа Сулак, улица Базарная, дом 70';
    final service = _Locations()
      ..rows = [
        SavedLocationResponse(
          id: 1,
          name: full,
          gisUniqueNumber: 'pBa01937',
          latitude: 0,
          longitude: 0,
          createdAt: '',
        ),
      ];
    await _open(
      t,
      service,
      const AddressBookScreen(),
      size: const Size(390, 844),
    );
    final title = find.text('ул. Базарная, д. 70');
    expect(title, findsOneWidget);
    expect(find.text('пгт Сулак'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(RegExp.escape(full))), findsWidgets);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.tap(find.byTooltip('Действия с домом'));
    await t.pumpAndSettle();
    await t.tap(find.text('Скопировать адрес'));
    await t.pumpAndSettle();
    expect(copied, full);
    await t.tap(title);
    await t.pumpAndSettle();
    expect(find.text(full), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Поиск по фамилии оставляет видимыми различия в именах', (
    t,
  ) async {
    final service = _Locations()
      ..rows = [
        for (final (id, name) in [(1, 'Абдулхакима'), (2, 'Абдулхалима')])
          SavedLocationResponse(
            id: id,
            name: 'город Махачкала, улица $name Исмаилова, дом 25',
            latitude: 0,
            longitude: 0,
            createdAt: '',
          ),
      ];
    await _open(
      t,
      service,
      const AddressBookScreen(),
      size: const Size(390, 844),
    );
    await t.enterText(find.byType(TextField), 'Исмаилова');
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    for (final suffix in ['кима', 'лима']) {
      final title = find.text('ул. Абдулха$suffix Исмаилова, д. 25');
      final span = t.widget<Text>(title).textSpan! as TextSpan;
      expect(
        span.children!
            .whereType<TextSpan>()
            .where((s) => s.style?.fontWeight == FontWeight.w700)
            .map((s) => s.text),
        [suffix, 'Исмаилова'],
      );
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('Копирование номера и выделение дома не мешают друг другу', (
    t,
  ) async {
    final service = _Locations()
      ..rows = [
        SavedLocationResponse(
          id: 1,
          name: 'ул. Мира, д. 2',
          gisUniqueNumber: 'pBa05001',
          cadastralNumber: '05:40:124:1',
          gisHouseKind: 'MKD',
          floors: 5,
          accountsCount: 65,
          totalArea: 4527.6,
          latitude: 0,
          longitude: 0,
          createdAt: '',
        ),
      ];
    await _open(
      t,
      service,
      const AddressBookScreen(),
      size: const Size(390, 844),
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final values = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        values.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    expect(
      find.textContaining(RegExp(r'4\s527,6\sм² · 5\sэтажей · 65\sЛС')),
      findsOneWidget,
    );
    await t.longPress(find.text('ГИС № pBa05001'));
    await t.pumpAndSettle();
    expect(find.text('Скопировано'), findsOneWidget);
    expect(values, ['pBa05001']);
    expect(find.byTooltip('Удалить выбранные'), findsNothing);
    await t.enterText(find.byType(TextField), '05:40:124');
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Скопировать Кад. №'));
    await t.pumpAndSettle();
    expect(values, ['pBa05001', '05:40:124:1']);
    await t.longPress(find.text('ул. Мира, д. 2'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Удалить выбранные'), findsOneWidget);
    expect(find.byTooltip('Скопировать Кад. №'), findsNothing);
    await t.tap(find.textContaining('05:40:124:1'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Удалить выбранные'), findsNothing);
    expect(values, hasLength(2));
  });

  testWidgets(
    'Таблица запрашивает сортировку всей выдачи, сохраняет адрес и тип',
    (t) async {
      final service = _Locations()
        ..matches = 1634
        ..rows = List.generate(100, (i) => _house(i + 1, _Kind.privateHouse));
      await _open(
        t,
        service,
        const AddressBookScreen(),
        size: const Size(1280, 800),
      );
      expect(find.text('Кадастровый номер'), findsOneWidget);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(
        t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      await t.enterText(find.byType(TextField), 'Мира');
      await t.tap(_label('ИЖС'));
      await t.pumpAndSettle();
      expect(service.countQueries.last, ('Мира', _Kind.privateHouse));
      expect(find.textContaining(RegExp(r'1\s634 дома')), findsOneWidget);
      for (final order in [
        HouseDirectorySort.areaAsc,
        HouseDirectorySort.areaDesc,
        null,
      ]) {
        await t.tap(find.text('Площадь, м²'));
        await t.pumpAndSettle();
        expect(service.sorts.last, order);
        expect(service.calls.last, (_Kind.privateHouse, 'Мира', 0, false));
      }
      await t.tap(find.text('Сбросить'));
      await t.pumpAndSettle();
      expect(service.calls.last, (null, null, 0, false));
      expect(service.sorts.last, isNull);
    },
  );

  testWidgets(
    'Список различает здания с одним адресом, карточка сохраняет идентификаторы',
    (t) async {
      final sameAddress = [
        for (final k in _Kind.values)
          SavedLocationResponse(
            id: k.index + 1,
            name: 'ул. Мира, д. 17',
            latitude: 0,
            longitude: 0,
            createdAt: '',
            gisHouseKind: k.gisCode,
            gisUniqueNumber: 'abc${1000 + k.index}',
            cadastralNumber: '05:40:123:${200 + k.index}',
            fiasHouseGuid: '11223344-2222-3333-4444-123456789012',
            totalArea: k == _Kind.unknown ? 0 : 84.5,
            floors: k == _Kind.unknown ? null : 2,
            accountsCount: k == _Kind.mkd ? 12 : null,
          ),
      ];
      final service = _Locations()..rows = sameAddress;
      await _open(
        t,
        service,
        const AddressBookScreen(),
        size: const Size(393, 808),
      );
      expect(
        t
            .widgetList<HouseTypeIllustration>(
              find.byType(HouseTypeIllustration),
            )
            .map((w) => w.kind),
        _Kind.values,
      );
      expect(find.textContaining('abc1000'), findsOneWidget);
      expect(find.textContaining('abc1001'), findsOneWidget);
      expect(find.textContaining('0 м²'), findsNothing);
      expect(find.textContaining('0 ЛС'), findsNothing);
      await t.tap(find.textContaining('abc1001'));
      await t.pumpAndSettle();
      expect(find.text('05:40:123:201'), findsOneWidget);
      expect(find.byTooltip('Скопировать · ФИАС / ГАР'), findsOneWidget);
      expect(find.text('84,5 м²'), findsOneWidget);
      await t.tap(find.byTooltip('Закрыть'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Сортировка'));
      await t.pumpAndSettle();
      await t.tap(
        find.ancestor(
          of: find.text('Сначала многоэтажные'),
          matching: find.byWidgetPredicate((w) => w is CheckedPopupMenuItem),
        ),
      );
      await t.pumpAndSettle();
      expect(service.sorts.last, HouseDirectorySort.floorsDesc);
      expect(service.calls.last.$3, 0);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Узкий экран переносит длинный адрес и позволяет скопировать ФИАС',
    (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final service = _Locations()
        ..rows = [
          SavedLocationResponse(
            id: 1,
            name:
                'Республика Дагестан, г. Махачкала, проспект Али-Гаджи Акушинского, дом 150А, корпус 1',
            latitude: 0,
            longitude: 0,
            createdAt: '',
            gisHouseKind: 'BLOCK',
            gisUniqueNumber: 'abc0502',
            cadastralNumber: '05:40:000031:17',
            fiasHouseGuid: '11223344-2222-3333-4444-123456789012',
            totalArea: 129.25,
            floors: 2,
            accountsCount: 34,
          ),
        ];
      await _open(
        t,
        service,
        const AddressBookScreen(),
        size: const Size(320, 568),
      );
      await t.enterText(find.byType(TextField), '11223344');
      await t.pump(const Duration(milliseconds: 320));
      await t.pumpAndSettle();
      expect(find.textContaining('11223344'), findsWidgets);
      await t.tap(find.byType(HouseTypeIllustration));
      await t.pumpAndSettle();
      final action = find.byTooltip('Скопировать · ФИАС / ГАР');
      await t.ensureVisible(action);
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.tap(action);
      await t.pump(const Duration(milliseconds: 1100));
      await t.pumpAndSettle();
      expect(copied, service.rows!.first.fiasHouseGuid);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Показывает только имеющиеся типы и снимает недоступный фильтр', (
    t,
  ) async {
    _Kind? selected;
    Future<void> show(Set<_Kind> kinds) async {
      await t.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: HouseKindFilter(
                value: selected,
                kinds: kinds,
                onChanged: (value) => selected = value,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    for (final kinds in <Set<_Kind>>[
      {},
      {_Kind.unknown},
      {_Kind.mkd, _Kind.unknown},
    ]) {
      await show(kinds);
      expect(_label('Все'), findsNothing);
      expect(find.byType(MenuAnchor), findsNothing);
    }
    await show({_Kind.mkd, _Kind.block, _Kind.unknown});
    expect(_label('Все'), findsOneWidget);
    expect(_label('Без типа'), findsOneWidget);
    expect(_label('ИЖС'), findsNothing);
    await t.tap(_label('Блок. застр.'));
    expect(selected, _Kind.block);
    await show({_Kind.mkd, _Kind.privateHouse});
    expect(selected, isNull);
    expect(_label('Без типа'), findsNothing);
    expect(_label('Блок. застр.'), findsNothing);
    await t.tap(_label('МКД'));
    expect(selected, _Kind.mkd);
    await show({_Kind.mkd});
    expect(selected, isNull);
    expect(_label('Все'), findsNothing);
  });

  testWidgets(
    'Адресная база сбрасывает страницу и массовый выбор при смене типа',
    (t) async {
      final service = _Locations();
      await _open(t, service, const AddressBookScreen());
      expect(
        find.byTooltip('Удалить все адреса без котельной'),
        findsOneWidget,
      );
      final scroll = t.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(service.calls.last.$3, 100);
      await t.longPress(find.text('Мира, 100'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Удалить выбранные'), findsOneWidget);
      await t.tap(_label('ИЖС'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Удалить выбранные'), findsNothing);
      expect(find.byTooltip('Удалить все адреса без котельной'), findsNothing);
      expect(service.calls.last, (_Kind.privateHouse, null, 0, false));
      expect(find.text('Мира, 202'), findsOneWidget);

      await t.enterText(find.byType(TextField), 'Мира');
      final delayed = service.pending = Completer();
      await t.tap(_label('МКД'));
      await t.pump();
      expect(service.calls.last, (_Kind.mkd, 'Мира', 0, false));
      await t.tap(_label('Блок. застр.'));
      await t.pump();
      delayed.complete([_house(909, _Kind.mkd)]);
      await t.pumpAndSettle();
      expect(service.calls.last, (_Kind.block, 'Мира', 0, false));
      expect(find.text('Мира, 909'), findsNothing);
      expect(find.text('Мира, 203'), findsOneWidget);
      await t.tap(_label('Все'));
      await t.pumpAndSettle();
      expect(service.calls.last, (null, 'Мира', 0, false));
      expect(find.byTooltip('Удалить все адреса без котельной'), findsNothing);
    },
  );

  testWidgets(
    'Узкий экран с клавиатурой оставляет выбор типа доступным при пустой выдаче',
    (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final service = _Locations();
      await _open(
        t,
        service,
        const AddressBookScreen(),
        size: const Size(320, 568),
      );
      t.view.viewInsets = const FakeViewPadding(bottom: 270);
      await t.enterText(find.byType(TextField), 'Нет');
      await t.pumpAndSettle();
      expect(find.text('Ничего не найдено'), findsOneWidget);
      await t.ensureVisible(_label('МКД'));
      await t.pumpAndSettle();
      await t.tap(_label('МКД'));
      await t.pumpAndSettle();
      expect(service.calls.last, (_Kind.mkd, 'Нет', 0, false));
      await t.tap(find.byTooltip('Очистить'));
      await t.pumpAndSettle();
      expect(service.calls.last, (_Kind.mkd, null, 0, false));
      expect(find.text('Мира, 201'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Единственный тип не занимает место в адресной базе и выборе дома',
    (t) async {
      final service = _Locations()..kinds = {_Kind.mkd};
      for (final screen in const [
        AddressBookScreen(),
        Scaffold(body: HouseSelectionDialog()),
      ]) {
        await _open(t, service, screen);
        expect(_label('Все'), findsNothing);
        expect(find.textContaining('Тип дома ·'), findsNothing);
        expect(service.calls.last.$1, isNull);
        await t.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'Офлайн в окне привязки сохраняет тип, адрес и ограничение по котельной',
    (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final cache = _Offline();
      final service = _Locations()..offline = true;
      await _open(
        t,
        service,
        const Scaffold(body: HouseSelectionDialog(unassignedOnly: true)),
        cache: cache,
        size: const Size(320, 568),
      );
      expect(service.scopes.last, (null, false, true));
      await t.enterText(find.byType(TextField), 'Мира');
      t.view.viewInsets = const FakeViewPadding(bottom: 270);
      await t.pumpAndSettle();
      await t.ensureVisible(_label('ИЖС'));
      await t.pumpAndSettle();
      await t.tap(_label('ИЖС'));
      await t.pumpAndSettle();
      expect(cache.queries.last['gis_house_kind'], 'ZHD');
      expect(cache.queries.last['unassigned_only'], 'true');
      expect(cache.queries.last['q'], 'Мира');
      expect(cache.queries.last['skip'], '0');
      expect(find.text('Мира, 10'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Постраничный выбор ограничивает типы выбранной котельной и возвращает дом',
    (t) async {
      final service = _Locations()..kinds = {_Kind.mkd, _Kind.block};
      int? chosen;
      await _open(
        t,
        service,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPagedHouseFilter(
                context,
                selectedId: null,
                assignedOnly: true,
                boilerHouseId: 17,
                onSelect: (id, _) => chosen = id,
              ),
              child: const Text('Выбрать'),
            ),
          ),
        ),
      );
      await t.tap(find.text('Выбрать'));
      await t.pumpAndSettle();
      expect(service.scopes.last, (17, true, false));
      expect(_label('ИЖС'), findsNothing);
      await t.enterText(find.byType(TextField), 'Мира');
      await t.pumpAndSettle();
      t.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.view.physicalSize = const Size(320, 568);
      t.view.viewInsets = const FakeViewPadding(bottom: 270);
      await t.pumpAndSettle();
      expect(find.text('Мира'), findsOneWidget);
      expect(_label('ИЖС'), findsNothing);
      await t.ensureVisible(_label('Блок. застр.'));
      await t.pumpAndSettle();
      await t.tap(_label('Блок. застр.'));
      await t.pumpAndSettle();
      expect(service.calls.last, (_Kind.block, 'Мира', 0, false));
      t.view.viewInsets = FakeViewPadding.zero;
      await t.pumpAndSettle();
      await t.tap(find.text('Мира, 300'));
      await t.pumpAndSettle();
      expect(chosen, 300);
    },
  );
}
