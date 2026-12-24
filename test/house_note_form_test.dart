import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:teploservice_flutter/models/location_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/permission_key.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/services/base_api_service.dart';
import 'package:teploservice_flutter/services/location_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';
import 'package:teploservice_flutter/widgets/house_form_dialog.dart';

import 'offline/fake_adapter.dart';

const _version = '2026-03-01T10:00:00Z';
const _next = '2026-03-01T10:03:00Z';
const _meta = {
  'notes': 'Старый текст',
  'address_source': 'ГАР',
  'management_contract': {'number': '12'},
};
const _house = {
  'id': 42,
  'name': 'Мира, 2',
  'latitude': 42.98,
  'longitude': 47.5,
  'created_at': _version,
  'updated_at': _version,
  'floors': 8,
  'additional_data': _meta,
  'photos': [
    {'id': 7, 'url': 'photo.jpg'},
  ],
  'accounts': [
    {'id': 4, 'account_number': '24', 'created_at': _version},
  ],
};

class _UK extends CurrentOrganizationFunction {
  @override
  OrganizationFunction build() => OrganizationFunction.uk;
}

class _Permissions extends PermissionStateNotifier {
  _Permissions(this.update);

  final bool update;

  @override
  PermissionSnapshot build() => PermissionSnapshot(
    isLoaded: true,
    permissions: {
      PermissionKey.savedLocationCreate: true,
      PermissionKey.savedLocationUpdate: update,
      PermissionKey.savedLocationRead: true,
    },
  );
}

class _Repo extends Fake implements SyncRepository {
  SavedLocationResponse? local;
  Map<String, dynamic>? queued;

  @override
  Future<T> transaction<T>(Future<T> Function() body) => body();

  @override
  Future<void> upsertSavedLocations(
    List<SavedLocationResponse> locations,
  ) async {
    local = locations.single;
  }

  @override
  Future<void> saveLocationEditOffline({
    required SavedLocationResponse local,
    required Map<String, dynamic> payload,
    required String? baseVersion,
  }) async {
    this.local = local;
    queued = payload;
  }
}

void main() {
  final note = find.byKey(const ValueKey('house-note'));
  final clear = find.byTooltip('Очистить примечание');
  late FakeAdapter server;
  late _Repo repo;
  late RealtimeEventBus bus;

  Future<void> open(
    WidgetTester t, {
    bool create = false,
    bool update = true,
    bool offline = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    repo = _Repo();
    bus = RealtimeEventBus();
    addTearDown(bus.dispose);
    server = FakeAdapter()
      ..on(
        'POST',
        '/api/v1/locations/',
        (req) => FakeReply(200, {..._house, ...req.data as Map}),
      )
      ..on(
        'PUT',
        '/api/v1/locations/42',
        (req) => FakeReply(200, {..._house, ...req.data as Map}),
      );
    final dio = fakeDio(server);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          dioProvider.overrideWithValue(dio),
          usersProvider.overrideWithValue(const AsyncData([])),
          isOfflineProvider.overrideWithValue(offline),
          canEditOfflineProvider.overrideWithValue(offline),
          syncRepositoryProvider.overrideWithValue(repo),
          locationServiceProvider.overrideWithValue(
            LocationService(dio, repo, hasRso: false),
          ),
          permissionStateProvider.overrideWith(() => _Permissions(update)),
          currentOrganizationFunctionProvider.overrideWith(_UK.new),
          realtimeEventBusProvider.overrideWithValue(bus),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<SavedLocationResponse>(
                  context: context,
                  builder: (_) => HouseFormDialog(
                    position: const LatLng(42.98, 47.5),
                    boilerHouseId: 0,
                    initialLocation: create
                        ? null
                        : SavedLocationResponse.fromJson(_house),
                  ),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Открыть'));
    await t.pumpAndSettle();
  }

  Future<void> save(WidgetTester t) async {
    await t.tap(find.text('Сохранить'));
    await t.pumpAndSettle();
    expect(find.byType(HouseFormDialog), findsNothing);
  }

  void incoming() => bus.publish(
    RealtimeDomainEvent.fromActionMap({
      'entity_type': 'saved_location',
      'entity_id': '42',
      'action_type': 'update',
      'updated_at': _next,
      'entity_data': {
        'additional_data': {
          ..._meta,
          'notes': 'Другой сотрудник',
          'address_source': 'ГИС',
        },
      },
    }),
  );

  testWidgets('Новый дом с многострочным примечанием', (t) async {
    await open(t, create: true, update: false);
    expect(clear, findsNothing);
    await t.enterText(find.byType(TextFormField).first, 'Мира, 2');
    await t.enterText(note, '  Ключ у диспетчера\nПодъезд 2  ');
    await save(t);
    expect(server.calls, contains('POST /api/v1/locations/'));
    expect(repo.local?.additionalData, {
      'notes': 'Ключ у диспетчера\nПодъезд 2',
    });
  });

  testWidgets('Можно править только примечание и отменить выход', (t) async {
    await open(t);
    expect(find.text('Старый текст'), findsOneWidget);
    expect(find.text('Есть изменения'), findsNothing);
    await t.enterText(note, 'Новый текст');
    await t.pumpAndSettle();
    expect(find.text('Есть изменения'), findsOneWidget);
    await t.tap(find.byTooltip('Закрыть'));
    await t.pumpAndSettle();
    await t.tap(find.text('Продолжить правку'));
    await t.pumpAndSettle();
    await save(t);
    expect(repo.local?.additionalData, {..._meta, 'notes': 'Новый текст'});
    expect(repo.local?.floors, 8);
    expect(repo.local?.name, _house['name']);
    expect(server.requests.last.headers['If-Unmodified-Since'], _version);
  });

  testWidgets('Очистка отправляет пустую строку только после сохранения', (
    t,
  ) async {
    await open(t);
    await t.tap(clear);
    await t.pumpAndSettle();
    expect(clear, findsNothing);
    expect(repo.local, isNull);
    await save(t);
    expect(repo.local?.additionalData, {..._meta, 'notes': ''});
  });

  testWidgets('Право создавать дома не даёт править существующий дом', (
    t,
  ) async {
    await open(t, update: false);
    expect(note, findsNothing);
    expect(clear, findsNothing);
    await t.tap(find.text('Сохранить'));
    await t.pump();
    expect(server.calls.where((call) => call.startsWith('PUT')), isEmpty);
  });

  testWidgets('Обновление с сервера подставляет нетронутое примечание', (
    t,
  ) async {
    await open(t);
    incoming();
    await t.pumpAndSettle();
    expect(find.text('Другой сотрудник'), findsOneWidget);
    expect(find.text('Есть изменения'), findsNothing);
    await save(t);
    expect(repo.local?.additionalData?['notes'], 'Другой сотрудник');
  });

  testWidgets('При одновременной правке можно выбрать текст с сервера', (
    t,
  ) async {
    await open(t);
    await t.tap(clear);
    incoming();
    await t.pumpAndSettle();
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Сохранить'))
          .onPressed,
      isNull,
    );
    await t.tap(find.text('Принять с сервера'));
    await t.pumpAndSettle();
    expect(find.text('Другой сотрудник'), findsOneWidget);
    await save(t);
    expect(repo.local?.additionalData?['notes'], 'Другой сотрудник');
    expect(server.requests.last.headers['If-Unmodified-Since'], _next);
  });

  testWidgets('При выборе из базы остаётся примечание выбранного дома', (
    t,
  ) async {
    await open(t, create: true);
    await t.enterText(note, 'Черновик для другого дома');
    server.on(
      'GET',
      '/api/v1/locations/',
      (_) => const FakeReply(200, [_house]),
    );
    await t.tap(find.text('Копировать из базы'));
    await t.pumpAndSettle();
    await t.tap(find.text('Мира, 2').last);
    await t.pumpAndSettle();
    expect(find.text('Старый текст'), findsOneWidget);
    await save(t);
    expect(server.calls, contains('PUT /api/v1/locations/42'));
    expect(repo.local?.additionalData, _meta);
  });

  testWidgets('При конфликте сохраняются выбранный текст и новые данные дома', (
    t,
  ) async {
    await open(t);
    await t.enterText(note, 'Мой текст');
    incoming();
    await t.pumpAndSettle();
    expect(find.text('Мой текст'), findsOneWidget);
    await t.tap(find.text('Оставить мой ввод'));
    await t.pumpAndSettle();
    await save(t);
    expect(repo.local?.additionalData, {
      ..._meta,
      'notes': 'Мой текст',
      'address_source': 'ГИС',
    });
    expect(server.requests.last.headers['If-Unmodified-Since'], _next);
  });

  testWidgets('Без сети остаются фотографии и ЛС, пробелы очищают текст', (
    t,
  ) async {
    await open(t, offline: true);
    await t.enterText(note, '  \n ');
    await save(t);
    expect(repo.local?.photos?.single.id, 7);
    expect(repo.local?.accounts?.single.id, 4);
    expect(repo.queued?['additional_data'], {..._meta, 'notes': ''});
    expect(server.calls.where((call) => call.startsWith('PUT')), isEmpty);
  });
}
