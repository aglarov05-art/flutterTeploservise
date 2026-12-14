import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/database/database.dart';
import 'package:teploservice_flutter/models/boiler_house_models.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/off_balance_screen.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/boiler_house_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';

const _version = '2026-11-30T12:00:00.146723Z';
const _house = <String, dynamic>{
  'id': 11,
  'name': 'Ленина, 1',
  'latitude': 42.1,
  'longitude': 47.2,
  'created_at': _version,
  'updated_at': _version,
  'boiler_house_id': null,
  'is_off_balance': true,
  'off_balance_reason': noBoilerBalanceReason,
  'off_balance_manual': false,
};

class _Permissions extends PermissionStateNotifier {
  final bool edit;
  final bool readBoilers;
  _Permissions(this.edit, this.readBoilers);
  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.savedLocationRead: true,
      PermissionKey.savedLocationUpdate: edit,
      PermissionKey.boilerHouseRead: readBoilers,
    },
  );
}

class _Organization extends CurrentOrganizationFunction {
  final OrganizationFunction mode;
  _Organization(this.mode);
  @override
  OrganizationFunction build() => mode;
}

class _Repo extends Fake implements SyncRepository {
  SavedLocationResponse? lastUpdate;
  @override
  Future<void> upsertSavedLocations(
    List<SavedLocationResponse> locations,
  ) async {
    lastUpdate = locations.single;
  }
}

class _Boilers extends Fake implements BoilerHouseService {
  @override
  Future<List<BoilerHouseResponse>> getAllBoilerHouses({
    bool forceRefresh = false,
  }) async => [
    BoilerHouseResponse(
      id: 37,
      address: 'Тепловая, 2',
      latitude: 42,
      longitude: 47,
      createdAt: _version,
    ),
  ];
}

class _Balance {
  final repo = _Repo();
  final requests = <RequestOptions>[];

  Future<void> show(
    WidgetTester tester, {
    bool manual = false,
    bool edit = true,
    bool readBoilers = true,
    bool offline = false,
    bool conflict = false,
    OrganizationFunction mode = OrganizationFunction.rso,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final dio = Dio();
    addTearDown(dio.close);
    final row = {
      ..._house,
      if (manual) ...{
        'off_balance_manual': true,
        'off_balance_reason': 'manual',
      },
    };
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          if (request.path == '/locations/off-balance/summary') {
            handler.resolve(
              Response(
                requestOptions: request,
                data: {
                  'houses': [if (row['is_off_balance'] == true) Map.of(row)],
                },
              ),
            );
            return;
          }
          if (request.method == 'PATCH') {
            if (conflict) {
              handler.reject(
                DioException.badResponse(
                  statusCode: 409,
                  requestOptions: request,
                  response: Response(
                    requestOptions: request,
                    statusCode: 409,
                    data: {'detail': 'Дом уже изменён'},
                  ),
                ),
              );
              return;
            }
            row['boiler_house_id'] = 37;
            row['is_off_balance'] = manual;
          } else if (request.method == 'POST') {
            row['is_off_balance'] = false;
            row['off_balance_manual'] = true;
            row['off_balance_reason'] = null;
          } else {
            fail('Unexpected request ${request.path}');
          }
          handler.resolve(Response(requestOptions: request, data: Map.of(row)));
        },
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          syncRepositoryProvider.overrideWithValue(repo),
          currentOrganizationFunctionProvider.overrideWith(
            () => _Organization(mode),
          ),
          permissionStateProvider.overrideWith(
            () => _Permissions(edit, readBoilers),
          ),
          isOfflineProvider.overrideWithValue(offline),
          boilerHouseServiceProvider.overrideWithValue(_Boilers()),
        ],
        child: const MaterialApp(home: OffBalanceScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> assign(WidgetTester tester, {bool manual = false}) async {
    await tester.tap(find.byKey(const ValueKey('balance_assign_11')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('balance_boiler_picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Тепловая, 2 · №37').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(manual ? 'Назначить' : 'Назначить и вернуть на баланс'),
    );
    await tester.pumpAndSettle();
  }
}

void main() {
  for (final mode in OrganizationFunction.values) {
    test(
      'Boiler removal keeps houses, photos and manual status in ${mode.name}',
      () async {
        final db = AppDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = SyncRepository(db, isRsoOnly: mode.isRsoOnly);
        await db
            .into(db.boilerHouses)
            .insert(const BoilerHousesCompanion(backendId: Value(37)));
        await db
            .into(db.incidents)
            .insert(
              const IncidentsCompanion(
                backendId: Value(9),
                boilerHouseId: Value(37),
              ),
            );
        await repo.upsertSavedLocations([
          for (final id in [11, 12, 13, 14])
            SavedLocationResponse.fromJson({
              ..._house,
              'id': id,
              'boiler_house_id': id == 13 ? 38 : 37,
              'is_off_balance': id == 12,
              'off_balance_reason': id == 12 ? 'manual' : null,
              'off_balance_manual': id == 12 || id == 14,
              'off_balance_since': id == 12 ? '2026-03-01' : null,
              'accounts_count': 3,
              if (id == 11)
                'photos': [
                  {'id': 81, 'url': '/a.jpg'},
                ],
            }),
        ]);
        final version = repo.snapshotVersion('saved_location');
        if (mode == OrganizationFunction.uk) {
          await repo.reconcileBoilerHouses([]);
        } else {
          final dio = Dio();
          addTearDown(dio.close);
          dio.interceptors.add(
            InterceptorsWrapper(
              onRequest: (r, handler) {
                final response = Response(
                  requestOptions: r,
                  statusCode: mode == OrganizationFunction.rso ? 204 : 404,
                );
                if (response.statusCode == 404) {
                  handler.reject(
                    DioException.badResponse(
                      statusCode: 404,
                      requestOptions: r,
                      response: response,
                    ),
                  );
                } else {
                  handler.resolve(response);
                }
              },
            ),
          );
          await BoilerHouseService(dio, repo).deleteBoilerHouse(37);
        }
        expect(repo.snapshotVersion('saved_location'), greaterThan(version));
        // A late WS event must be idempotent.
        await repo.deleteBoilerHouseCascade(37);
        final homes = {
          for (final h in await db.select(db.savedLocations).get())
            h.backendId: h,
        };
        expect(homes, hasLength(4));
        expect(homes[11]!.boilerHouseId, isNull);
        expect(homes[11]!.isOffBalance, mode.isRsoOnly);
        expect(
          homes[11]!.offBalanceReason,
          mode.isRsoOnly ? noBoilerBalanceReason : null,
        );
        expect(homes[11]!.accounts, 3);
        expect(homes[12]!.boilerHouseId, isNull);
        expect(homes[12]!.offBalanceReason, 'manual');
        expect(homes[12]!.offBalanceManual, isTrue);
        expect(homes[12]!.offBalanceSince, '2026-03-01');
        expect(homes[13]!.boilerHouseId, 38);
        expect(homes[14]!.boilerHouseId, isNull);
        expect(homes[14]!.isOffBalance, isFalse);
        expect(homes[14]!.offBalanceManual, isTrue);
        expect((await db.select(db.housePhotos).getSingle()).houseId, 11);
        expect(await db.select(db.boilerHouses).get(), isEmpty);
        expect(await db.select(db.incidents).get(), isEmpty);
      },
    );
  }

  test('Loss of boiler read access alone does not detach houses', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = SyncRepository(db, isRsoOnly: true);
    await db
        .into(db.boilerHouses)
        .insert(const BoilerHousesCompanion(backendId: Value(37)));
    await repo.upsertSavedLocations([
      SavedLocationResponse.fromJson({
        ..._house,
        'boiler_house_id': 37,
        'is_off_balance': false,
      }),
    ]);
    await repo.reconcileBoilerHouses([], cascade: false);
    final house = await db.select(db.savedLocations).getSingle();
    expect(house.boilerHouseId, 37);
    expect(house.isOffBalance, isFalse);
  });

  test(
    'Full snapshot retains removed houses, active and assignment searches use distinct scopes',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = SyncRepository(db);
      final dio = Dio();
      addTearDown(dio.close);
      final requests = <RequestOptions>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            requests.add(request);
            final q = request.queryParameters;
            handler.resolve(
              Response(
                requestOptions: request,
                data: [
                  if (q['off_balance'] == 'all') _house,
                  if (q['unassigned_only'] != true)
                    {
                      ..._house,
                      'id': 12,
                      'boiler_house_id': 37,
                      'is_off_balance': false,
                      'off_balance_reason': null,
                    },
                ],
              ),
            );
          },
        ),
      );
      final service = LocationService(dio, repo, hasRso: true);
      expect(await service.getAllSavedLocations(), hasLength(2));
      final stored = (await db.select(db.savedLocations).get()).singleWhere(
        (h) => h.backendId == 11,
      );
      expect(stored.isOffBalance, isTrue);
      expect(stored.offBalanceReason, noBoilerBalanceReason);
      expect((await service.searchHouses()).single.id, 12);
      expect(
        requests.last.queryParameters.containsKey('assigned_only'),
        isFalse,
      );
      expect(requests.last.queryParameters['off_balance'], 'exclude');
      expect((await service.searchHouses(unassignedOnly: true)).single.id, 11);
      final uk = LocationService(dio, repo, hasRso: false);
      await uk.searchHouses();
      expect(
        requests.last.queryParameters.containsKey('assigned_only'),
        isFalse,
      );
      await uk.searchHouses(unassignedOnly: true);
      expect(requests.last.queryParameters['off_balance'], 'exclude');
    },
  );

  testWidgets(
    'RSO assigns an unbound house with one conditional PATCH and updates the local snapshot',
    (tester) async {
      final ui = _Balance();
      await ui.show(tester);
      expect(find.text('Нет привязки к котельной'), findsOneWidget);
      expect(find.text('Вернуть на баланс'), findsOneWidget);
      await ui.assign(tester);
      final request = ui.requests.singleWhere((r) => r.method != 'GET');
      expect(request.method, 'PATCH');
      expect(request.path, '/locations/11/boiler-house');
      expect(request.headers['If-Unmodified-Since'], _version);
      expect(request.data, {'boiler_house_id': 37});
      expect(ui.repo.lastUpdate?.isOffBalance, false);
      expect(find.text('Нет снятых с баланса домов'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Combined organization retains manual status until a separate return is confirmed',
    (tester) async {
      final ui = _Balance();
      await ui.show(tester, manual: true, mode: OrganizationFunction.both);
      await ui.assign(tester, manual: true);
      expect(ui.repo.lastUpdate?.isOffBalance, true);
      expect(ui.requests.where((r) => r.method == 'POST'), isEmpty);
      await tester.tap(find.text('Вернуть на баланс'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Вернуть на баланс'));
      await tester.pumpAndSettle();
      expect(ui.repo.lastUpdate?.isOffBalance, false);
      expect(
        ui.requests.singleWhere((r) => r.method == 'POST').path,
        '/locations/11/off-balance',
      );
    },
  );

  for (final mode in OrganizationFunction.values) {
    testWidgets('Manual return without boiler read access in ${mode.name}', (
      tester,
    ) async {
      final ui = _Balance();
      await ui.show(
        tester,
        mode: mode,
        manual: !mode.isRsoOnly,
        readBoilers: false,
      );
      expect(find.text('Назначить котельную'), findsNothing);
      await tester.tap(find.text('Вернуть на баланс'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Вернуть на баланс'));
      await tester.pumpAndSettle();
      expect(ui.requests.singleWhere((r) => r.method == 'POST').data, {
        'is_off_balance': false,
      });
      final result = ui.repo.lastUpdate!;
      expect(result.offBalanceManual, isTrue);
      expect(result.boilerHouseId, isNull);
      expect(result.isOffBalanceFor(isRsoOnly: mode.isRsoOnly), isFalse);
    });
  }

  for (final edit in [true, false]) {
    testWidgets(
      'Assignment requires both update and boiler access (edit=$edit)',
      (tester) async {
        await _Balance().show(tester, edit: edit, readBoilers: !edit);
        expect(find.text('Назначить котельную'), findsNothing);
        expect(
          find.text('Вернуть на баланс'),
          edit ? findsOneWidget : findsNothing,
        );
      },
    );
  }

  testWidgets(
    'No offline mutation or false success for a server-only assignment',
    (tester) async {
      final ui = _Balance();
      await ui.show(tester, offline: true);
      await tester.tap(find.text('Назначить котельную'));
      await tester.pumpAndSettle();
      expect(find.textContaining('нужно подключение'), findsOneWidget);
      expect(ui.requests, hasLength(1));
    },
  );

  testWidgets(
    'Conflict refreshes the summary and leaves local status untouched',
    (tester) async {
      final ui = _Balance();
      await ui.show(tester, conflict: true);
      await ui.assign(tester);
      expect(ui.requests.where((r) => r.method == 'GET'), hasLength(2));
      expect(ui.repo.lastUpdate, isNull);
      expect(find.text('Назначить котельную'), findsOneWidget);
    },
  );
}
