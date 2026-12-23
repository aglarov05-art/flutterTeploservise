import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:teploservice_flutter/models/api_models.dart';
import 'package:teploservice_flutter/models/incident_models.dart';
import 'package:teploservice_flutter/models/organization_models.dart';
import 'package:teploservice_flutter/models/telemetry_models.dart';
import 'package:teploservice_flutter/models/user_role.dart';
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
  final versions = <String?>[];
  late final done = Completer<void>();
  @override
  Future<void> updateIncidentOffline(
    IncidentUpdate update, {
    bool resume = false,
    String? baseVersion,
  }) async {
    queued.add(update);
    versions.add(baseVersion);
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
  _Fixture({
    String? severity = '1',
    String? startedAt,
    String? finishedAt,
    String? registration,
    String? portalStatus,
  }) : original = IncidentResponse(
         id: 45,
         status: IncidentStatus.open,
         title: 'Порыв',
         updatedAt: '2026-12-15T12:00:00Z',
         description: 'Учебное описание',
         severity: severity,
         startedAt: startedAt,
         finishedAt: finishedAt,
         gisAppealGuid: registration == null ? null : 'test-45',
         gisAppealDate: registration,
         gisAppealStatus: portalStatus,
       );
  final IncidentResponse original;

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
    bool? queueAllowed,
    bool allowOfflineEdit = true,
    OrganizationFunction org = OrganizationFunction.uk,
    List<APIUserResponse> users = const [],
  }) async {
    addTearDown(bus.dispose);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentOrganizationFunctionProvider.overrideWithBuild((_, _) => org),
          permissionStateProvider.overrideWith(_Permissions.new),
          mapDataProvider.overrideWith(_Map.new),
          usersProvider.overrideWithValue(AsyncData(users)),
          telemetryOverviewProvider.overrideWith(_Overview.new),
          incidentVerificationsSummaryProvider.overrideWith(_Summary.new),
          incidentServiceProvider.overrideWithValue(service),
          syncRepositoryProvider.overrideWithValue(local),
          realtimeEventBusProvider.overrideWithValue(bus),
          isOfflineProvider.overrideWithValue(offline),
          canEditOfflineProvider.overrideWithValue(queueAllowed ?? (offline && allowOfflineEdit)),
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
    if (original.isGisWithdrawn) return;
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

  testWidgets('Правка отозванного обращения не меняет статус', (t) async {
    f = _Fixture(
      registration: '2026-12-01T10:27:19Z',
      portalStatus: 'Отозвано',
    );
    await f.open(t);
    expect(find.text('Отозвано'), findsOneWidget);
    expect(find.text('Открыт'), findsNothing);
    expect(find.text('В работе'), findsNothing);
    expect(find.text('Время решения'), findsNothing);
    final provider = incidentFormControllerProvider(f.original);
    final controller = f.container.read(provider.notifier);
    controller.updateStatus(IncidentStatus.inProgress);
    expect(f.container.read(provider).status, IncidentStatus.closed);
    controller.updateDescription('Новое описание');
    await t.pumpAndSettle();
    await f.save(t);
    final json = f.service.edits.single.$2.toJson();
    expect(json['description'], 'Новое описание');
    expect(json.containsKey('status'), isFalse);
    expect(json.containsKey('resolved_at'), isFalse);
    f.service.done.complete(f.original);
    await f.closed(t);
  });

  testWidgets('ГИС на 320 px показывает срок и не пересылает расписание', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    f = _Fixture(
      registration: '2026-12-01T10:27:19Z',
      startedAt: '2026-12-15T08:03:00Z',
    );
    await f.open(t);
    final provider = incidentFormControllerProvider(f.original);
    final state = f.container.read(provider);
    expect(state.createdAt.toUtc(), DateTime.utc(2026, 12, 1, 10, 27, 19));
    expect(state.startedAt, state.createdAt);
    expect(state.finishedAt?.toUtc(), DateTime.utc(2026, 12, 11, 10, 27, 19));
    expect(find.text('Регистрация в ГИС ЖКХ'), findsOneWidget);
    expect(find.text('Срок ответа · 10 дней с регистрации'), findsOneWidget);
    expect(find.text('Авто-завершение по окончании'), findsNothing);
    expect(find.text('Время начала'), findsNothing);
    expect(find.text('Время завершения'), findsNothing);
    await f.save(t);
    final json = f.service.edits.single.$2.toJson();
    for (final name in [
      'created_at',
      'started_at',
      'finished_at',
      'auto_resolve_on_finish',
    ]) {
      expect(json.containsKey(name), isFalse, reason: name);
    }
    f.service.done.complete(f.updated);
    await f.closed(t);
  });

  for (final create in [true, false]) {
    testWidgets(
      '320×568 — заголовок, котельная, серьёзность и ФИО, создание=$create',
      (t) async {
        t.view.physicalSize = const Size(320, 568);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final user = APIUserResponse(
          id: 21,
          username: 'demo',
          email: 'demo@example.org',
          fullName: 'Учебный Администратор',
          role: UserRole.admin,
          createdAt: '2026-01-01',
        );
        await f.open(
          t,
          create: create,
          org: OrganizationFunction.both,
          users: [user],
        );
        final provider = incidentFormControllerProvider(
          create ? null : f.original,
        );
        final control = f.container.read(provider.notifier);
        control.updateTitle('Учебный инцидент');
        await t.pumpAndSettle();
        final unassigned = find.text('Не назначен');
        await t.ensureVisible(unassigned);
        await t.pumpAndSettle();
        await t.tap(unassigned);
        await t.pumpAndSettle();
        final option = find.text(user.formattedDisplayName).hitTestable();
        expect(
          t.renderObject<RenderParagraph>(option).didExceedMaxLines,
          isFalse,
        );
        await t.tap(option);
        await t.pumpAndSettle();
        for (final label in [
          create ? 'Новый инцидент' : 'Редактирование',
          'Без котельной (УК / общедомовой)',
          '1 · Критическая',
          '2 · Высокая',
          '3 · Обычная',
          user.formattedDisplayName,
        ]) {
          final field = find.text(label);
          await t.ensureVisible(field);
          await t.pumpAndSettle();
          final paragraph = t.renderObject<RenderParagraph>(field);
          expect(paragraph.didExceedMaxLines, isFalse, reason: label);
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: label.length),
          );
          expect(
            boxes.last.bottom,
            lessThanOrEqualTo(paragraph.size.height + 0.1),
            reason: label,
          );
          if (label.startsWith('Без котельной') ||
              label == user.formattedDisplayName) {
            final container = find
                .ancestor(of: field, matching: find.byType(InputDecorator))
                .first;
            expect(
              t.getBottomRight(field).dy,
              lessThanOrEqualTo(t.getBottomRight(container).dy),
              reason: label,
            );
          }
          expect(field.hitTestable(), findsOneWidget, reason: label);
        }
        final severity = find.text('2 · Высокая');
        await t.ensureVisible(severity);
        await t.pumpAndSettle();
        await t.tap(severity);
        await t.pumpAndSettle();
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('Выйти без сохранения?'), findsOneWidget);
        await t.tap(find.text('Продолжить правку'));
        await t.pumpAndSettle();
        final draft = f.container.read(provider);
        expect(draft.severity, '2');
        expect(draft.assignedTo, user.id);
        expect(draft.title, 'Учебный инцидент');
        expect(find.text('Сохранить').hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Свой тип — пробелы не меняют черновик, после исправления подсказка исчезает',
    (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await f.open(t, org: OrganizationFunction.both);
      final provider = incidentFormControllerProvider(f.original);
      final type = find.text('Порыв');
      await t.ensureVisible(type);
      await t.pumpAndSettle();
      await t.tap(type);
      await t.pumpAndSettle();
      await t.tap(find.text('Свой'));
      await t.pumpAndSettle();
      final input = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await t.enterText(input, '   ');
      await t.tap(find.text('Применить'));
      await t.pumpAndSettle();
      expect(find.text('Укажите тип инцидента'), findsOneWidget);
      expect(f.container.read(provider).title, 'Порыв');
      await t.enterText(input, '  Новый случай  ');
      await t.pumpAndSettle();
      expect(find.text('Укажите тип инцидента'), findsNothing);
      await t.tap(find.text('Применить'));
      await t.pumpAndSettle();
      expect(f.container.read(provider).title, 'Новый случай');
      await f.unsaved(t);
      expect(f.container.read(provider).title, 'Новый случай');
      expect(t.takeException(), isNull);
    },
  );

  void expectNoScheduleOrSeverity(IncidentUpdate update) {
    final json = update.toJson();
    expect(json['status'], 'in_progress');
    for (final field in ['severity', 'started_at', 'finished_at']) {
      expect(json.containsKey(field), isFalse, reason: field);
    }
  }

  for (final offline in [false, true]) {
    testWidgets(
      'Только статус из кэша не меняет точность времени или уровень, offline=$offline',
      (t) async {
        f = _Fixture(
          severity: '3',
          startedAt: '2026-12-15T17:46:11',
          finishedAt: '2026-12-15T21:40:00',
        );
        await f.open(t, offline: offline);
        await f.save(t);
        final patch = offline
            ? f.local.queued.single
            : f.service.edits.single.$2;
        expectNoScheduleOrSeverity(patch);
        final server = <String, dynamic>{
          'severity': 'medium',
          'started_at': '2026-12-15T17:46:11.448Z',
          'finished_at': '2026-12-15T21:40:00.123456Z',
        };
        final updated = {...server, ...patch.toJson()};
        for (final entry in server.entries) {
          expect(updated[entry.key], entry.value);
        }
        if (offline) {
          f.local.done.complete();
        } else {
          f.service.done.complete(f.updated);
        }
        await f.closed(t);
      },
    );
  }

  testWidgets(
    'Возврат к исходному уровню и времени не подменяет medium числом и не меняет часовой пояс',
    (t) async {
      f = _Fixture(
        severity: 'medium',
        startedAt: '2026-12-15T17:46:11.448+03:00',
        finishedAt: '2026-12-15T21:40:00.123456Z',
      );
      await f.open(t);
      final ctrl = f.container.read(
        incidentFormControllerProvider(f.original).notifier,
      );
      ctrl.updateSeverity('2');
      ctrl.updateSeverity('3');
      ctrl.updateStartedAt(
        DateTime.parse('2026-12-15T14:46:11.448Z').toLocal(),
      );
      await f.save(t);
      expectNoScheduleOrSeverity(f.service.edits.single.$2);
      f.service.done.complete(f.updated);
      await f.closed(t);
    },
  );

  testWidgets(
    'Явные изменения времени и уровня отправляются точно, в том числе микросекунды',
    (t) async {
      f = _Fixture(severity: 'medium', startedAt: '2026-12-15T14:46:11Z');
      await f.open(t);
      final ctrl = f.container.read(
        incidentFormControllerProvider(f.original).notifier,
      );
      ctrl.updateSeverity('2');
      ctrl.updateStartedAt(DateTime.parse('2026-12-15T17:46:11.448+03:00'));
      ctrl.updateFinishedAt(DateTime.parse('2026-12-15T21:40:00.123456Z'));
      await f.save(t);
      final json = f.service.edits.single.$2.toJson();
      expect(json['severity'], '2');
      expect(json['started_at'], '2026-12-15T14:46:11.448Z');
      expect(json['finished_at'], '2026-12-15T21:40:00.123456Z');
      f.service.done.complete(f.updated);
      await f.closed(t);
    },
  );

  testWidgets(
    'Входящее изменение уровня и времени становится основой сохранения статуса',
    (t) async {
      await f.open(t);
      f.bus.publish(
        RealtimeDomainEvent(
          entityType: 'incident',
          entityId: '45',
          entityIdInt: 45,
          action: RealtimeAction.update,
          rawAction: 'update',
          receivedAt: DateTime.now(),
          entityData: const {
            'severity': 'medium',
            'started_at': '2026-12-15T14:46:11.448Z',
            'finished_at': '2026-12-15T21:40:00.888Z',
          },
        ),
      );
      await t.pumpAndSettle();
      final state = f.container.read(
        incidentFormControllerProvider(f.original),
      );
      expect(state.startedAt?.millisecond, 448);
      expect(state.finishedAt?.millisecond, 888);
      expect(incidentSeverityCode(state.severity), 3);
      await f.save(t);
      expectNoScheduleOrSeverity(f.service.edits.single.$2);
      f.service.done.complete(f.updated);
      await f.closed(t);
    },
  );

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

  testWidgets('При наличии связи форма дожидается локальной записи до отправки', (tester) async {
    await f.open(tester, queueAllowed: true);
    await f.save(tester);
    expect(f.local.queued.single.id, 45);
    expect(f.local.versions.single, f.original.updatedAt);
    expect(f.service.edits, isEmpty);
    expect(f.result, isEmpty);
    f.local.done.complete();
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
