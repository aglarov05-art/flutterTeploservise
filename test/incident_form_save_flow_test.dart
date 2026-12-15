import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/providers/boiler_digital_twin_provider.dart';
import 'package:teploservice_flutter/providers/connectivity_provider.dart';
import 'package:teploservice_flutter/providers/incident_form_controller.dart';
import 'package:teploservice_flutter/providers/map_providers.dart';
import 'package:teploservice_flutter/providers/offline_edit_permission.dart';
import 'package:teploservice_flutter/repositories/sync_repository.dart';
import 'package:teploservice_flutter/screens/incident_form_screen.dart';
import 'package:teploservice_flutter/services/incident_service.dart';
import 'package:teploservice_flutter/services/permission_service.dart';
import 'package:teploservice_flutter/services/realtime_event_bus.dart';
import 'package:teploservice_flutter/services/tenant_service.dart';
import 'package:teploservice_flutter/services/user_service.dart';

class _Map extends MapData {
  @override
  MapDataState build() => MapDataState();
}

class _Permissions extends PermissionStateNotifier {
  @override
  PermissionSnapshot build() => const PermissionSnapshot();
}

class _Overview extends TelemetryOverviewNotifier {
  @override
  Map<int, TelemetryOverviewModel> build() => const {};
  @override
  Future<void> refresh() async {}
}

class _Summary extends IncidentVerificationsSummaryNotifier {
  @override
  Map<int, IncidentTelemetryVerificationSummaryModel> build() => const {};
  @override
  Future<void> refresh() async {}
}

class _Local extends Fake implements SyncRepository {
  final queued = <IncidentUpdate>[];
  late final done = Completer<void>();
  @override
  Future<void> updateIncidentOffline(
    IncidentUpdate update, {
    bool resume = false,
  }) async {
    queued.add(update);
    await done.future;
  }
}

class _Service extends Fake implements IncidentService {
  final edits = <(int, IncidentUpdate, String?)>[];
  final creates = <IncidentCreate>[];
  late Completer<IncidentResponse> done = Completer<IncidentResponse>();

  @override
  Future<IncidentResponse> updateIncident(
    int id,
    IncidentUpdate update, {
    String? ifUnmodifiedSince,
    String? idempotencyKey,
  }) {
    edits.add((id, update, ifUnmodifiedSince));
    return done.future;
  }

  @override
  Future<IncidentResponse> createIncident(
    IncidentCreate incident, {
    String? idempotencyKey,
  }) {
    creates.add(incident);
    return done.future;
  }

  void error(int status) {
    final req = RequestOptions(path: '/incidents/45');
    done.completeError(
      DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: req,
          statusCode: status,
          data: status == 409
              ? {
                  'code': 'version_conflict',
                  'current_entity': {
                    'id': 45,
                    'status': 'resolved',
                    'updated_at': '2026-12-15T12:05:00Z',
                  },
                }
              : 'Ошибка учебной записи',
        ),
      ),
    );
  }
}

class _Fixture {
  final service = _Service();
  final local = _Local();
  final bus = RealtimeEventBus();
  final result = <bool?>[];
  late final ProviderContainer container;
  final original = IncidentResponse(
    id: 45,
    status: IncidentStatus.open,
    title: 'Порыв',
    updatedAt: '2026-12-15T12:00:00Z',
    description: 'Учебное описание',
    severity: '1',
  );
  IncidentResponse get updated => IncidentResponse(
    id: 45,
    status: IncidentStatus.inProgress,
    title: 'Порыв',
    updatedAt: '2026-12-15T12:02:00Z',
  );

  Future<void> open(
    WidgetTester tester, {
    bool create = false,
    bool offline = false,
    bool allowOfflineEdit = true,
  }) async {
    addTearDown(bus.dispose);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentOrganizationFunctionProvider.overrideWithBuild(
            (_, _) => OrganizationFunction.uk,
          ),
          permissionStateProvider.overrideWith(_Permissions.new),
          mapDataProvider.overrideWith(_Map.new),
          usersProvider.overrideWithValue(const AsyncData([])),
          telemetryOverviewProvider.overrideWith(_Overview.new),
          incidentVerificationsSummaryProvider.overrideWith(_Summary.new),
          incidentServiceProvider.overrideWithValue(service),
          syncRepositoryProvider.overrideWithValue(local),
          realtimeEventBusProvider.overrideWithValue(bus),
          isOfflineProvider.overrideWithValue(offline),
          canEditOfflineProvider.overrideWithValue(offline && allowOfflineEdit),
        ],
        child: MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('Карточка инцидента')),
        ),
      ),
    );
    nav.currentState!
        .push<bool>(
          MaterialPageRoute<bool>(
            builder: (_) => IncidentFormScreen(
              initialIncident: create ? null : original,
              presetTitle: create ? 'Порыв' : null,
            ),
          ),
        )
        .then(result.add);
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(IncidentFormScreen)),
      listen: false,
    );
    await tester.ensureVisible(find.text('В работе'));
    await tester.tap(find.text('В работе'));
    await tester.pumpAndSettle();
    expect(
      container
          .read(incidentFormControllerProvider(create ? null : original))
          .status,
      IncidentStatus.inProgress,
    );
  }

  Future<void> save(WidgetTester tester, {bool twice = false}) async {
    await tester.tap(find.text('Сохранить'));
    if (twice) await tester.tap(find.text('Сохранить'));
    // Реальная задержка записи даёт Flutter время заменить кнопку индикатором.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Сохранить'), findsNothing);
    expect(result, isEmpty);
  }

  Future<void> closed(WidgetTester tester) async {
    await tester.pumpAndSettle();
    expect(find.byType(IncidentFormScreen), findsNothing);
    expect(find.text('Выйти без сохранения?'), findsNothing);
    expect(find.text('Карточка инцидента'), findsOneWidget);
    expect(result, [true]);
    expect(tester.takeException(), isNull);
  }

  Future<void> unsaved(WidgetTester tester) async {
    await tester.pumpAndSettle();
    expect(result, isEmpty);
    expect(
      container.read(incidentFormControllerProvider(original)).status,
      IncidentStatus.inProgress,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Выйти без сохранения?'), findsOneWidget);
    await tester.tap(find.text('Продолжить правку'));
    await tester.pumpAndSettle();
    expect(find.byType(IncidentFormScreen), findsOneWidget);
  }
}

void main() {
  late _Fixture f;
  setUp(() => f = _Fixture());

  testWidgets(
    'Открыт → В работе, один запрос и возврат в карточку после ответа',
    (tester) async {
      await f.open(tester);
      await f.save(tester);
      final (id, patch, version) = f.service.edits.single;
      expect(id, 45);
      expect(patch.status, IncidentStatus.inProgress);
      expect(version, f.original.updatedAt);
      f.service.done.complete(f.updated);
      await f.closed(tester);
    },
  );

  testWidgets('Собственное событие обновления до ответа не блокирует переход', (
    tester,
  ) async {
    await f.open(tester);
    await f.save(tester);
    f.bus.publish(
      RealtimeDomainEvent(
        entityType: 'incident',
        entityId: '45',
        entityIdInt: 45,
        action: RealtimeAction.update,
        rawAction: 'update',
        receivedAt: DateTime.now(),
        entityData: const {
          'id': 45,
          'status': 'in_progress',
          'updated_at': '2026-12-15T12:02:00Z',
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Принять с сервера'), findsNothing);
    f.service.done.complete(f.updated);
    await f.closed(tester);
  });

  testWidgets(
    'Ошибка записи оставляет статус и защиту выхода, повтор возвращает успех',
    (tester) async {
      await f.open(tester);
      await f.save(tester);
      f.service.error(422);
      await f.unsaved(tester);
      expect(find.textContaining('Ошибка 422'), findsOneWidget);
      f.service.done = Completer<IncidentResponse>();
      await f.save(tester);
      expect(f.service.edits, hasLength(2));
      f.service.done.complete(f.updated);
      await f.closed(tester);
    },
  );

  testWidgets(
    'Конфликт версий не сбрасывает изменённый статус и защиту выхода',
    (tester) async {
      await f.open(tester);
      await f.save(tester);
      f.service.error(409);
      await f.unsaved(tester);
      expect(find.text('Принять с сервера'), findsOneWidget);
      expect(find.text('Оставить мой ввод'), findsOneWidget);
      expect(f.service.edits, hasLength(1));
    },
  );

  testWidgets(
    'Двойное нажатие и Назад во время записи не создают второй запрос или диалог',
    (tester) async {
      await f.open(tester);
      await f.save(tester, twice: true);
      expect(f.service.edits, hasLength(1));
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Выйти без сохранения?'), findsNothing);
      f.service.done.complete(f.updated);
      await f.closed(tester);
    },
  );

  testWidgets('Новый инцидент возвращает результат после создания', (
    tester,
  ) async {
    await f.open(tester, create: true);
    await f.save(tester);
    expect(f.service.creates.single.status, IncidentStatus.inProgress);
    expect(f.service.edits, isEmpty);
    f.service.done.complete(f.updated);
    await f.closed(tester);
  });

  testWidgets('Без офлайн-права нет записи и выход требует подтверждения', (
    tester,
  ) async {
    await f.open(tester, offline: true, allowOfflineEdit: false);
    await tester.tap(find.text('Сохранить'));
    await f.unsaved(tester);
    expect(
      find.textContaining('нет прав на редактирование без сети'),
      findsOneWidget,
    );
    expect(f.service.edits, isEmpty);
    expect(f.local.queued, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выйти'));
    await tester.pumpAndSettle();
    expect(f.result, [null]);
    expect(find.text('Карточка инцидента'), findsOneWidget);
  });

  testWidgets('Оставить мой ввод после 409 и явно повторить с новой версией', (
    tester,
  ) async {
    await f.open(tester);
    await f.save(tester);
    f.service.error(409);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Оставить мой ввод'));
    await tester.tap(find.text('Оставить мой ввод'));
    await tester.pumpAndSettle();
    expect(f.service.edits, hasLength(1));
    f.service.done = Completer<IncidentResponse>();
    await f.save(tester);
    expect(f.service.edits, hasLength(2));
    expect(f.service.edits.last.$2.status, IncidentStatus.inProgress);
    expect(f.service.edits.last.$3, '2026-12-15T12:05:00Z');
    f.service.done.complete(f.updated);
    await f.closed(tester);
  });

  testWidgets('Без сети успешное помещение правки в очередь закрывает форму', (
    tester,
  ) async {
    await f.open(tester, offline: true);
    await f.save(tester);
    expect(f.local.queued.single.status, IncidentStatus.inProgress);
    expect(f.service.edits, isEmpty);
    f.local.done.complete();
    await f.closed(tester);
  });
}
